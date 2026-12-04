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
    func rebuildFiltersRow() {
        filtersStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }

        let allPill = createPillButton(title: libraryCollectionPillTitle, category: .all)
        configureCollectionPill(allPill, menu: makeLibraryCollectionMenu(),
            accessibilityLabel: "Library: \(library.collection.title)")
        filtersStackView.addArrangedSubview(allPill)


        // 3. "Favorites" Pill
        let favPill = createPillButton(title: "Favorites", category: .favorites)
        filtersStackView.addArrangedSubview(favPill)

        // 4. Custom Playlist Pills
        for name in library.playlists.keys.sorted() {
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
            config.baseForegroundColor = Theme.secondaryText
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
            config.baseForegroundColor = Theme.secondaryText
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
                return outgoing
            }
            newPill.configuration = config
        } else {
            newPill.setTitle("＋ Playlist", for: .normal)
            newPill.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
            newPill.setTitleColor(Theme.secondaryText, for: .normal)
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
        let activeBg = Theme.text
        let activeFg = Theme.background
        let inactiveFg = Theme.secondaryText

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
            + library.playlists.keys.sorted().map { .playlist($0) }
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
            self?.library.playlists[name] = []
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
                self.playback.source = .playlist
                self.playback.items = self.filteredTracks
                self.playback.context = name.uppercased()
                self.playback.index = 0
                self.playCurrentTrack()
            }
        }
        
        let deleteAction = UIAction(title: "Delete Playlist", image: PlaybackIcon.trash.image(size: 17), attributes: .destructive) { [weak self] _ in
            self?.deletePlaylist(named: name)
        }
        
        return UIMenu(title: name, children: [playAction, deleteAction])
    }
    
    func deletePlaylist(named title: String) {
        library.playlists.removeValue(forKey: title)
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
            return library.collection.title.uppercased()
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
            categoryTracks = library.tracks.filter { library.favorites.contains($0.url.lastPathComponent) }
        case .playlist(let name):
            let filenames = library.playlists[name] ?? []
            categoryTracks = library.tracks.filter { filenames.contains($0.url.lastPathComponent) }
        }

        // Only update player header if nothing is playing; when playing, playerHeaderLabel displays currentPlaybackContext
        if playback.audio == nil {
            playerHeaderLabel?.text = playback.items.isEmpty ? activeFilterHeaderTitle() : playback.context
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
        let pendingSelection = !playback.isLoading ? nil : playback.index.flatMap { index in
            queue.indices.contains(index) ? queue[index].url.lastPathComponent : nil
        }
        let selectedFile = pendingSelection ?? playback.audio?.url?.lastPathComponent ?? persistedSettings.lastTrackFile
        if let selectedFile {
            let existing = playback.index.flatMap { queue.indices.contains($0) && queue[$0].url.lastPathComponent == selectedFile ? $0 : nil }
            let index = existing ?? queue.lastIndex(where: { $0.url.lastPathComponent == selectedFile })
            if playback.index != index { playback.index = index }
        } else if playback.index != nil {
            playback.index = nil
        }

        updateCollectionEmptyState()
        for track in filteredTracks.prefix(20) { Track.prepareThumbnail(for: track.url) }
        tableView.reloadData()
        updateMiniPlayerUI()

        // Browsing and searching must not reshuffle the active playback queue.
        if playback.shuffle, playback.items.isEmpty { rebuildShuffleQueue() }
    }

    @objc func updateFilterPillBorders() {
        let borderCol = Theme.border.resolvedColor(with: self.view.traitCollection).cgColor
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
