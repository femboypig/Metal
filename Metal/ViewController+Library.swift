import Bridge
import Core
//
//  ViewController+Library.swift
//  Metal
//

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

    // MARK: - Local Persistence Loading

    func loadLocalUserData() {
        _ = songsDirectoryURL
        migrateNestedMetalLayoutIfNeeded()
        loadTrackMetadataCache()

        let savedSettings = LocalStateFiles.read(MetalSettingsDocument.self, at: settingsFileURL)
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

        favoriteTracks = Set(persistedSettings.favoriteTracks)
        libraryCollection = persistedSettings.libraryCollection.flatMap(LibraryCollection.init(rawValue:)) ?? .all
        trackImportedAt = persistedSettings.importedTrackDates ?? [:]

        let savedPlaylists = LocalStateFiles.read([String: [String]].self, at: playlistsFileURL)
        if case let .found(savedPlaylists) = savedPlaylists {
            playlists = savedPlaylists
        } else {
            playlists = UserDefaults.standard.dictionary(forKey: "Metal_Playlists") as? [String: [String]] ?? [:]
            if case .missing = savedPlaylists { savePlaylists() }
        }
    }

    func savePlaylists() {
        UserDefaults.standard.set(playlists, forKey: "Metal_Playlists")
        writeJSON(playlists, to: playlistsFileURL)
        publishWidgetRecommendations()
    }

    func saveSettings() {
        guard !isRestoringPersistentState else { return }

        persistedSettings.favoriteTracks = favoriteTracks.sorted()
        persistedSettings.shuffleEnabled = isShuffleEnabled
        persistedSettings.repeatEnabled = isRepeatEnabled
        persistedSettings.libraryCollection = libraryCollection.rawValue
        persistedSettings.importedTrackDates = trackImportedAt

        let queue = currentQueue
        let selected = currentPlaybackTrack() ?? currentTrackIndex.flatMap { queue.indices.contains($0) ? queue[$0] : nil }
        if let selected {
            let filename = selected.url.lastPathComponent
            if audioPlayer?.url == selected.url, let player = audioPlayer {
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
        writeJSON(persistedSettings, to: settingsFileURL)
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL) {
        LocalStateFiles.save(value, at: url)
    }

    // MARK: - Playlists Pill Selector Generator

    func rebuildFiltersRow() {
        filtersStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let allPill = createPillButton(title: libraryCollectionPillTitle, category: .all)
        configureCollectionPill(allPill, menu: makeLibraryCollectionMenu(),
            accessibilityLabel: "Library: \(libraryCollection.title)")
        filtersStackView.addArrangedSubview(allPill)


        // 3. "Favorites" Pill
        let favPill = createPillButton(title: "Favorites", category: .favorites)
        filtersStackView.addArrangedSubview(favPill)

        // 4. Custom Playlist Pills
        for name in playlists.keys.sorted() {
            let pill = createPillButton(title: name, category: .playlist(name))

            // Native Context Menu on long press
            pill.showsMenuAsPrimaryAction = false
            pill.menu = makePlaylistContextMenu(name: name)

            filtersStackView.addArrangedSubview(pill)
        }

        // 5. "+ Playlist" Pill
        let newPill = UIButton(type: .system)
        newPill.translatesAutoresizingMaskIntoConstraints = false
        newPill.backgroundColor = .clear
        newPill.layer.cornerRadius = 16
        newPill.layer.borderWidth = 0

        if #available(iOS 26.0, *) {
            var config = UIButton.Configuration.plain()
            config.image = PlaybackIcon.plus.image(size: 13)
            config.imagePadding = 4
            config.title = "Playlist"
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
            config.baseForegroundColor = secondaryTextColor()
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
                return outgoing
            }
            newPill.configuration = config
        } else if #available(iOS 15.0, *) {
            var config = UIButton.Configuration.plain()
            config.image = PlaybackIcon.plus.image(size: 13)
            config.imagePadding = 4
            config.title = "Playlist"
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
            config.baseForegroundColor = secondaryTextColor()
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
                return outgoing
            }
            newPill.configuration = config
        } else {
            newPill.setTitle("＋ Playlist", for: .normal)
            newPill.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
            newPill.setTitleColor(secondaryTextColor(), for: .normal)
            newPill.contentEdgeInsets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        }

        newPill.titleLabel?.numberOfLines = 1
        newPill.titleLabel?.lineBreakMode = .byClipping
        newPill.setContentHuggingPriority(.required, for: .horizontal)
        newPill.setContentCompressionResistancePriority(.required, for: .horizontal)

        newPill.addTarget(self, action: #selector(createNewPlaylistTapped), for: .touchUpInside)
        filtersStackView.addArrangedSubview(newPill)
    }

    func createPillButton(title: String, category: FilterCategory) -> UIButton {
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(title, for: .normal)
        button.layer.cornerRadius = 16
        button.clipsToBounds = true

        let isActive = (activeFilter == category)
        let activeBg = primaryTextColor()
        let activeFg = primaryBackgroundColor()
        let inactiveFg = secondaryTextColor()

        if #available(iOS 26.0, *) {
            var config = UIButton.Configuration.plain()
            config.title = title
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
            config.baseForegroundColor = isActive ? activeFg : inactiveFg
            config.background.backgroundColor = isActive ? activeBg : .clear
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.systemFont(ofSize: 13, weight: isActive ? .bold : .semibold)
                return outgoing
            }
            button.configuration = config
        } else if #available(iOS 15.0, *) {
            var config = UIButton.Configuration.plain()
            config.title = title
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
            config.baseForegroundColor = isActive ? activeFg : inactiveFg
            config.background.backgroundColor = isActive ? activeBg : .clear
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.systemFont(ofSize: 13, weight: isActive ? .bold : .semibold)
                return outgoing
            }
            button.configuration = config
        } else {
            button.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: isActive ? .bold : .semibold)
            button.setTitleColor(isActive ? activeFg : inactiveFg, for: .normal)
            button.contentEdgeInsets = UIEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
            button.backgroundColor = isActive ? activeBg : .clear
        }

        button.titleLabel?.numberOfLines = 1
        button.titleLabel?.lineBreakMode = .byClipping
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.layer.borderWidth = 0

        button.addTarget(self, action: #selector(filterPillTapped(_:)), for: .touchUpInside)

        objc_setAssociatedObject(button, &ViewController.categoryAssociationKey, category, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        return button
    }

    @objc func filterPillTapped(_ sender: UIButton) {
        guard let category = objc_getAssociatedObject(sender, &ViewController.categoryAssociationKey) as? FilterCategory else { return }

        let categories: [FilterCategory] = [.all, .favorites]
            + playlists.keys.sorted().map { .playlist($0) }
        guard let oldIdx = categories.firstIndex(of: activeFilter),
              let newIdx = categories.firstIndex(of: category) else { return }

        activeFilter = category
        filterTracks()
        rebuildFiltersRow()

        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()

        // Slide animation based on direction
        let direction: UISwipeGestureRecognizer.Direction = (newIdx > oldIdx) ? .left : .right
        animateTableFilter(direction: direction)
    }

    @objc func createNewPlaylistTapped() {
        presentCustomInputSheet(title: "New Playlist", placeholder: "Playlist Name", submitTitle: "Create") { [weak self] name in
            self?.playlists[name] = []
            self?.savePlaylists()
            self?.rebuildFiltersRow()
            self?.showToast(message: "Created playlist \(name)", success: true)
        }
    }

    func makePlaylistContextMenu(name: String) -> UIMenu {
        let playAction = UIAction(title: "Play Playlist", image: PlaybackIcon.play.image(size: 20)) { [weak self] _ in
            guard let self = self else { return }
            self.activeFilter = .playlist(name)
            self.filterTracks()
            self.rebuildFiltersRow()
            if !self.filteredTracks.isEmpty {
                self.playbackSource = .playlist
                self.playbackQueue = self.filteredTracks
                self.currentPlaybackContext = name.uppercased()
                self.currentTrackIndex = 0
                self.playCurrentTrack()
            }
        }
        
        let deleteAction = UIAction(title: "Delete Playlist", image: PlaybackIcon.trash.image(size: 17), attributes: .destructive) { [weak self] _ in
            self?.deletePlaylist(named: name)
        }
        
        return UIMenu(title: name, children: [playAction, deleteAction])
    }
    
    func deletePlaylist(named title: String) {
        playlists.removeValue(forKey: title)
        savePlaylists()
        
        if case .playlist(let name) = activeFilter, name == title {
            activeFilter = .all
        }
        
        filterTracks()
        rebuildFiltersRow()
        showToast(message: "Deleted playlist \(title)", success: true)
    }

    func activeFilterHeaderTitle() -> String {
        switch activeFilter {
        case .all:
            return libraryCollection.title.uppercased()
        case .favorites:
            return "FAVORITES"
        case .playlist(let name):
            return name.uppercased()
        }
    }

    func filterTracks() {
        let searchText = searchBar.text ?? ""

        // 1. Filter by category
        let categoryTracks: [Track]
        switch activeFilter {
        case .all:
            categoryTracks = tracksForLibraryCollection()
        case .favorites:
            categoryTracks = tracks.filter { favoriteTracks.contains($0.url.lastPathComponent) }
        case .playlist(let name):
            let filenames = playlists[name] ?? []
            categoryTracks = tracks.filter { filenames.contains($0.url.lastPathComponent) }
        }

        // Only update player header if nothing is playing; when playing, playerHeaderLabel displays currentPlaybackContext
        if audioPlayer == nil {
            playerHeaderLabel?.text = playbackQueue.isEmpty ? activeFilterHeaderTitle() : currentPlaybackContext
        }

        // 2. Filter by search text
        if searchText.isEmpty {
            filteredTracks = categoryTracks
        } else {
            filteredTracks = categoryTracks.filter { track in
                track.title.localizedCaseInsensitiveContains(searchText) || track.artist.localizedCaseInsensitiveContains(searchText)
            }
        }

        // Playback indices belong to the queue, independently of this filtered view.
        let queue = currentQueue
        let pendingSelection = playbackLoadRequest == nil ? nil : currentTrackIndex.flatMap { index in
            queue.indices.contains(index) ? queue[index].url.lastPathComponent : nil
        }
        let selectedFile = pendingSelection ?? audioPlayer?.url?.lastPathComponent ?? persistedSettings.lastTrackFile
        if let selectedFile {
            let existing = currentTrackIndex.flatMap { queue.indices.contains($0) && queue[$0].url.lastPathComponent == selectedFile ? $0 : nil }
            let index = existing ?? queue.lastIndex(where: { $0.url.lastPathComponent == selectedFile })
            if currentTrackIndex != index { currentTrackIndex = index }
        } else if currentTrackIndex != nil {
            currentTrackIndex = nil
        }

        updateCollectionEmptyState()
        for track in filteredTracks.prefix(20) { Track.prepareThumbnail(for: track.url) }
        tableView.reloadData()
        updateMiniPlayerUI()

        // Browsing and searching must not reshuffle the active playback queue.
        if isShuffleEnabled, playbackQueue.isEmpty { rebuildShuffleQueue() }
    }

    // MARK: - Favorites Toggling Action

    func toggleFavorite(track: Track) {
        let filename = track.url.lastPathComponent
        if favoriteTracks.contains(filename) {
            favoriteTracks.remove(filename)
        } else {
            favoriteTracks.insert(filename)
        }
        var changes = listeningTelemetry.favoriteChanges ?? []
        changes.append(ListeningFavoriteChange(filename: filename,
            timestamp: Date().timeIntervalSince1970, added: favoriteTracks.contains(filename)))
        listeningTelemetry.favoriteChanges = Array(changes.suffix(500))
        saveListeningTelemetry()
        updateIntelligenceDetailTargets()
        UserDefaults.standard.set(Array(favoriteTracks), forKey: "Metal_Favorites")
        saveSettings()
        publishWidgetRecommendations()
        tableView.reloadData()

        if activeFilter == .favorites {
            filterTracks()
        }
        updatePlayerFavoriteButton()
        updateRemoteFavoriteCommand()
        if activeFilter == .all, libraryCollection == .rediscover { filterTracks() }
        refreshCollectionMenus()
        updateMiniPlayerUI()
    }

    @objc func playerFavoriteTapped() {
        guard let track = currentPlaybackTrack() else { return }
        toggleFavorite(track: track)

        let impact = UIImpactFeedbackGenerator(style: .medium)
        impact.impactOccurred()

        // Pop scaling animation on player action icon
        playerFavoriteButton.transform = CGAffineTransform(scaleX: 1.3, y: 1.3)
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.5, initialSpringVelocity: 0.5, options: [], animations: {
            self.playerFavoriteButton.transform = .identity
        }, completion: nil)
    }

    func updatePlayerFavoriteButton() {
        let track = currentPlaybackTrack()
        let isFavorite = track.map { favoriteTracks.contains($0.url.lastPathComponent) } ?? false
        let icon: PlaybackIcon = isFavorite ? .heartFilled : .heartOutline
        playerFavoriteButton?.setImage(icon.image(size: 24), for: .normal)
        playerFavoriteButton?.isEnabled = track != nil
        playerFavoriteButton?.accessibilityTraits = isFavorite ? [.button, .selected] : .button
        playerFavoriteButton?.accessibilityLabel = isFavorite ? "Remove from Favorites" : "Add to Favorites"
        playerFavoriteButton?.tintColor = isFavorite ? primaryButtonColor() : primaryTextColor()
    }

    // MARK: - Library Logic & Secure Import

    var songsDirectoryURL: URL {
        let fileManager = FileManager.default
        let allFolder = metalRootDirectoryURL.appendingPathComponent("All", isDirectory: true)
        if !fileManager.fileExists(atPath: allFolder.path) {
            try? fileManager.createDirectory(at: allFolder, withIntermediateDirectories: true, attributes: nil)
        }
        return allFolder
    }

    var metalRootDirectoryURL: URL {
        let fileManager = FileManager.default
        guard let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
            fatalError("Documents directory not available")
        }
        return documentsURL
    }

    var settingsFileURL: URL {
        metalRootDirectoryURL.appendingPathComponent("settings.json")
    }

    var playlistsFileURL: URL {
        metalRootDirectoryURL.appendingPathComponent("playlists.json")
    }

    var trackMetadataCacheFileURL: URL {
        metalRootDirectoryURL.appendingPathComponent("track-metadata.json")
    }

    func loadTrackMetadataCache() {
        guard let data = try? Data(contentsOf: trackMetadataCacheFileURL),
              let cache = try? JSONDecoder().decode([String: TrackMetadataSnapshot].self, from: data) else {
            trackMetadataCache = [:]
            return
        }
        trackMetadataCache = cache
    }

    func saveTrackMetadataCache() {
        writeJSON(trackMetadataCache, to: trackMetadataCacheFileURL)
    }

    private func migrateNestedMetalLayoutIfNeeded() {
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

    func discoverExternalAudioChanges() {
        let folder = songsDirectoryURL
        let documents = metalRootDirectoryURL
        let old = observedAudioFiles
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
        let fileManager = FileManager.default
        let songsDir = songsDirectoryURL
        let audioExtensions = LocalAudioFiles.extensions

        // Documents is shown as the Metal app folder in Files, so this becomes Metal/All.
        if let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first {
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

        do {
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
            trackImportedAt = trackImportedAt.filter { liveIDs.contains($0.key) }
            for url in audioFiles where trackImportedAt[url.lastPathComponent] == nil {
                // Legacy Files imports predate the explicit import journal.
                let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
                trackImportedAt[url.lastPathComponent] = min(Date().timeIntervalSince1970,
                    created?.timeIntervalSince1970 ?? Date().timeIntervalSince1970)
            }

            libraryLoadGeneration += 1
            let generation = libraryLoadGeneration
            libraryMetadataTask?.cancel()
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
            refreshIntelligenceIndex(files: audioFiles, invalidated: invalidated)

            filterTracks()
            if playbackQueue.isEmpty {
                playbackSource = .library
                playbackQueue = tracks
            }
            prepareAudioVibes()
            for track in tracks { Track.prepareThumbnail(for: track.url, visible: false) }
            rebuildFiltersRow()
            saveSettings()

            if !uncachedURLs.isEmpty {
                libraryMetadataTask = Task.detached(priority: .utility) { [weak self] in
                    var loaded: [String: TrackMetadataSnapshot] = [:]
                    for url in uncachedURLs {
                        guard !Task.isCancelled else { return }
                        loaded[url.lastPathComponent] = await Track.loadMetadata(for: url)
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
        if UIApplication.shared.applicationState == .active { YourVibeNotifications.shared.update(for: self) }
    }

    func applyLoadedTrackMetadata(_ loaded: [String: TrackMetadataSnapshot]) {
        guard !loaded.isEmpty else { return }
        let playingFilename = audioPlayer?.url?.lastPathComponent
        let selectedFilename = currentTrackIndex.flatMap { index in
            currentQueue.indices.contains(index) ? currentQueue[index].url.lastPathComponent : nil
        }

        trackMetadataCache.merge(loaded) { _, new in new }
        let liveFilenames = Set(tracks.map { $0.url.lastPathComponent })
        trackMetadataCache = trackMetadataCache.filter { liveFilenames.contains($0.key) }
        saveTrackMetadataCache()

        tracks = tracks.map { track in
            Track(url: track.url, metadata: trackMetadataCache[track.url.lastPathComponent])
        }
        tracks.sort { $0.title.localizedCompare($1.title) == .orderedAscending }
        let byID = Dictionary(tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        playbackQueue = playbackQueue.compactMap { byID[$0.url.lastPathComponent] }
        filterTracks()

        let currentFilename = playbackLoadRequest == nil
            ? playingFilename ?? selectedFilename
            : selectedFilename ?? playingFilename
        if let currentFilename,
           let newIndex = currentTrackIndex.flatMap({ currentQueue.indices.contains($0) && currentQueue[$0].url.lastPathComponent == currentFilename ? $0 : nil })
                ?? currentQueue.lastIndex(where: { $0.url.lastPathComponent == currentFilename }) {
            currentTrackIndex = newIndex
        }
        if playingFilename != nil {
            updateMiniPlayerUI()
            updateNowPlayingInfo()
        }
        tableView.reloadData()
        scheduleWidgetRecommendationsPublish()
        refreshCollectionMenus()
    }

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
        let featureCount = intelligenceAnalyses.values.filter { !$0.embedding.isEmpty }.count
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
        let vibe = pulseVibe
        let seed = UInt64(max(0, now.timeIntervalSince1970 / MetalWidgetBridge.recommendationInterval))
        let work = intelligenceRankingWork(from: vibeCandidates(now: now), previousTrackID: playing,
            recentTrackIDs: recent, reservedTrackIDs: [], previousUpcoming: [], seed: seed, mode: vibe, date: now)
        let byID = Dictionary(tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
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
        let songsDir = songsDirectoryURL

        libraryImportQueue.async { [weak self] in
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
            DispatchQueue.main.async {
                guard let self else { return }
                guard !completed.isEmpty else {
                    self.showToast(message: "Could not import music", success: false)
                    return
                }
                let now = Date().timeIntervalSince1970
                for id in completed where self.trackImportedAt[id] == nil { self.trackImportedAt[id] = now }
                self.loadLocalTracks()
                IntelligenceBackgroundAnalysis.shared.didImport(completed)
                self.showToast(message: "Imported \(completed.count) song(s)", success: true)
            }
        }
    }

    func removeFromPlaylist(track: Track, name: String) {
        var list = playlists[name] ?? []
        let filename = track.url.lastPathComponent
        if let idx = list.firstIndex(of: filename) {
            list.remove(at: idx)
            playlists[name] = list
            savePlaylists()
            filterTracks()
            showToast(message: "Removed from \(name)", success: true)
        }
    }

    func deleteTrack(at index: Int) {
        guard filteredTracks.indices.contains(index) else { return }
        deleteTrack(track: filteredTracks[index])
    }

    func deleteTrack(track: Track) {
        let playingURL = audioPlayer?.url
        // Queue indices can differ from library indices after a remix.
        if playingURL == track.url {
            if let player = audioPlayer {
                updateListeningTelemetry(with: player)
                finishListeningTelemetry(completed: false, skipped: false,
                    progress: player.duration > 0 ? player.currentTime / player.duration : 0, reason: .selection)
            }
            cancelSleepFade()
            audioPlayer?.stop()
            audioPlayer = nil
            updateTimer?.invalidate()
            currentTrackIndex = nil
        }

        playbackQueue.removeAll { $0.url == track.url }
        if let playingURL, playingURL != track.url {
            currentTrackIndex = playbackQueue.firstIndex { $0.url == playingURL }
        }
        if isShuffleEnabled { rebuildShuffleQueue() }
        try? FileManager.default.removeItem(at: track.url)
        loadLocalTracks()
        showToast(message: "Removed song from shelf", success: true)
    }

    // MARK: - Mini Player Interaction

    func miniPlayerTrack() -> Track? {
        if let playing = currentPlaybackTrack() {
            return playing
        } else if let index = currentTrackIndex, currentQueue.indices.contains(index) {
            return currentQueue[index]
        } else if let lastFile = persistedSettings.lastTrackFile, let saved = tracks.first(where: { $0.url.lastPathComponent == lastFile }) {
            return saved
        } else {
            return filteredTracks.first ?? tracks.first
        }
    }

    @objc func miniFavoriteTapped() {
        guard let track = miniPlayerTrack() else { return }
        toggleFavorite(track: track)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard !UIAccessibility.isReduceMotionEnabled, let button = miniFavoriteButton else { return }
        button.transform = CGAffineTransform(scaleX: 1.16, y: 1.16)
        UIView.animate(withDuration: 0.24, delay: 0, usingSpringWithDamping: 0.72,
            initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            button.transform = .identity
        }
    }

    private func updateMiniFavoriteButton(for track: Track?) {
        let isFavorite = track.map { favoriteTracks.contains($0.url.lastPathComponent) } ?? false
        let icon: PlaybackIcon = isFavorite ? .heartFilled : .heartOutline
        miniFavoriteButton?.setImage(icon.image(size: 22), for: .normal)
        miniFavoriteButton?.isEnabled = track != nil
        miniFavoriteButton?.accessibilityTraits = isFavorite ? [.button, .selected] : .button
        miniFavoriteButton?.accessibilityLabel = isFavorite ? "Remove from Favorites" : "Add to Favorites"
    }

    @objc func miniPlayerTapped(_ sender: UITapGestureRecognizer) {
        let location = sender.location(in: miniPlayerView)
        let favoriteFrame = miniFavoriteButton.convert(miniFavoriteButton.bounds, to: miniPlayerView)
        let playFrame = miniPlayPauseButton.convert(miniPlayPauseButton.bounds, to: miniPlayerView)
        if favoriteFrame.contains(location) || playFrame.contains(location) { return }

        setPlayerPresented(true)
    }

    func updateMiniPlayerUI() {
        updatePulsePlayButton()
        guard !tracks.isEmpty else {
            miniTitleLabel?.text = "No Tracks Loaded"
            miniArtistLabel?.text = "Import music files to begin"
            miniPlayPauseButton?.isEnabled = false
            updateMiniFavoriteButton(for: nil)
            miniPlayPauseButton?.setImage(PlaybackIcon.play.image(size: 22), for: .normal)
            miniPlayPauseButton?.accessibilityLabel = "Play"
            miniArtistLabel?.isHidden = false
            applyMiniPlayerColors(useArtworkBackground: false)
            miniPlayerView?.backgroundColor = miniPlayerBackgroundColor()
            miniCoverView?.setArtwork(nil, seed: nil)
            return
        }

        miniPlayPauseButton?.isEnabled = true

        guard let track = miniPlayerTrack() else {
            miniTitleLabel?.text = "No Track Selected"
            miniArtistLabel?.text = "Select a song below"
            miniPlayPauseButton?.setImage(PlaybackIcon.play.image(size: 22), for: .normal)
            miniPlayPauseButton?.accessibilityLabel = "Play"
            miniPlayPauseButton?.isEnabled = false
            miniArtistLabel?.isHidden = false
            updateMiniFavoriteButton(for: nil)
            applyMiniPlayerColors(useArtworkBackground: false)
            miniPlayerView?.backgroundColor = miniPlayerBackgroundColor()
            miniCoverView?.setArtwork(nil, seed: nil)
            return
        }

        updateMiniFavoriteButton(for: track)
        miniTitleLabel?.text = track.title
        if track.artist != "Unknown Artist" && !track.artist.isEmpty {
            miniArtistLabel?.text = track.artist
            miniArtistLabel?.isHidden = false
        } else {
            miniArtistLabel?.text = ""
            miniArtistLabel?.isHidden = true
        }

        let isPlaying = audioPlayer?.isPlaying == true
        let playIcon: PlaybackIcon = isPlaying ? .pause : .play
        miniPlayPauseButton?.setImage(playIcon.image(size: 22), for: .normal)
        miniPlayPauseButton?.accessibilityLabel = isPlaying ? "Pause" : "Play"

        miniCoverView?.setArtwork(track.presentationArtwork, seed: track.title, trackURL: track.url)
        if let artwork = miniCoverView?.image {
            if #available(iOS 26.0, *) {
                applyMiniPlayerColors(useArtworkBackground: false)
                miniPlayerView?.backgroundColor = .clear
            } else {
                applyMiniPlayerColors(useArtworkBackground: true)
                miniPlayerView?.backgroundColor = artwork.spotifyPanelColor
            }
        } else {
            applyMiniPlayerColors(useArtworkBackground: false)
            if #available(iOS 26.0, *) {
                miniPlayerView?.backgroundColor = .clear
            } else {
                miniPlayerView?.backgroundColor = miniPlayerBackgroundColor()
            }
        }

    }

    private func applyMiniPlayerColors(useArtworkBackground: Bool) {
        miniTitleLabel?.textColor = useArtworkBackground ? .white : primaryTextColor()
        miniArtistLabel?.textColor = useArtworkBackground
            ? UIColor.white.withAlphaComponent(0.68)
            : secondaryTextColor()
        let controlsColor = useArtworkBackground ? UIColor.white : primaryTextColor()
        miniPlayPauseButton?.tintColor = controlsColor
        let isFavorite = miniPlayerTrack().map { favoriteTracks.contains($0.url.lastPathComponent) } ?? false
        miniFavoriteButton?.tintColor = isFavorite ? primaryButtonColor() : controlsColor
    }

    @objc func updateFilterPillBorders() {
        let borderCol = cardBorderColor().resolvedColor(with: self.view.traitCollection).cgColor
        floatingFiltersContainer?.layer.borderColor = borderCol
        for subview in filtersStackView?.arrangedSubviews ?? [] {
            if let button = subview as? UIButton {
                if button.layer.borderWidth > 0 {
                    button.layer.borderColor = borderCol
                }
            }
        }
    }
}

private extension UIImage {
    var spotifyPanelColor: UIColor {
        guard let input = CIImage(image: self) else {
            return UIColor(red: 0.105, green: 0.105, blue: 0.118, alpha: 0.98)
        }

        let extent = input.extent
        let filter = CIFilter(name: "CIAreaAverage", parameters: [
            kCIInputImageKey: input,
            kCIInputExtentKey: CIVector(cgRect: extent)
        ])
        guard let output = filter?.outputImage else {
            return UIColor(red: 0.105, green: 0.105, blue: 0.118, alpha: 0.98)
        }

        var bitmap = [UInt8](repeating: 0, count: 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(
            output,
            toBitmap: &bitmap,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: nil
        )

        let red = max(0.08, CGFloat(bitmap[0]) / 255.0 * 0.48)
        let green = max(0.08, CGFloat(bitmap[1]) / 255.0 * 0.48)
        let blue = max(0.08, CGFloat(bitmap[2]) / 255.0 * 0.48)
        return UIColor(red: red, green: green, blue: blue, alpha: 0.98)
    }
}

// MARK: - UISearchBarDelegate
extension ViewController: UISearchBarDelegate {
    public func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
        setLibraryCollapsed(false, animated: true)
    }

    public func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        filterTracks()
    }

    public func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
        becomeFirstResponder()
    }
}
