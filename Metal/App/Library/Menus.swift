import PlayerUI
import Design
import Player
import Library
import UIKit
import AVFoundation

extension ViewController {
    func makeTrackContextMenu(for track: Track, at index: Int, isPlayer: Bool = false) -> UIMenu {
        var actions: [UIMenuElement] = []
        
        if isPlayer {
            let vibe = UIAction(title: "Play more like that", image: UIImage(systemName: "dot.radiowaves.left.and.right")) { [weak self] _ in
                self?.continueTrackVibe(from: track)
            }
            actions.append(UIMenu(options: .displayInline, children: [vibe]))
        }

        // 1. Play / Pause Action
        if !isPlayer {
            let isCurrent = (playback.audio != nil && playback.audio?.url == track.url && playback.audio?.isPlaying == true)
            let playTitle = isCurrent ? "Pause" : "Play"
            let playIcon: PlaybackIcon = isCurrent ? .pause : .play
            let playAction = UIAction(title: playTitle, image: playIcon.image(size: 20)) { [weak self] _ in
                guard let self = self else { return }
                if isCurrent {
                    self.playPauseTapped()
                } else if index < self.filteredTracks.count {
                    let indexPath = IndexPath(row: index, section: 0)
                    self.tableView(self.tableView, didSelectRowAt: indexPath)
                }
            }
            actions.append(playAction)
        }
        
        // 2. Add to Playlist Submenu
        var playlistElements: [UIMenuElement] = []
        let sortedPlaylists = library.playlists.keys.sorted()
        for name in sortedPlaylists {
            let inPlaylist = library.playlists[name]?.contains(track.url.lastPathComponent) == true
            let icon = inPlaylist ? "checkmark" : "music.note.list"
            let item = UIAction(title: name, image: UIImage(systemName: icon)) { [weak self] _ in
                self?.addTrackToPlaylist(track: track, playlistName: name)
            }
            playlistElements.append(item)
        }
        
        let newPlaylistAction = UIAction(title: "New Playlist...", image: PlaybackIcon.plus.image(size: 20)) { [weak self] _ in
            self?.presentCustomInputSheet(title: "New Playlist", placeholder: "Playlist Name", submitTitle: "Create") { [weak self] name in
                self?.library.playlists[name] = [track.url.lastPathComponent]
                self?.savePlaylists()
                self?.rebuildFiltersRow()
                self?.showToast(message: "Created and added to \(name)", success: true)
            }
        }
        playlistElements.append(newPlaylistAction)
        
        let playlistMenu = UIMenu(title: "Add to Playlist", image: PlaybackIcon.plusCircle.image(size: 17), children: playlistElements)
        actions.append(playlistMenu)
        
        // 3. Share Song
        let shareAction = UIAction(title: "Share Song", image: PlaybackIcon.share.image(size: 17)) { [weak self] _ in
            self?.shareTrack(track)
        }
        actions.append(shareAction)
        
        // 4. Sleep Timer
        let sleepTitle = playback.sleep.endDate.map { $0 > Date() ? "Sleep Timer · On" : "Sleep Timer" } ?? "Sleep Timer"
        let sleepTimerAction = UIAction(title: sleepTitle, image: PlaybackIcon.sleep.image(size: 17)) { [weak self] _ in
            self?.showSleepTimerSelector()
        }
        actions.append(sleepTimerAction)
        
        // 5. Remove from Playlist (if activeFilter is playlist)
        if case .playlist(let playlistName) = activeFilter {
            let removeAction = UIAction(title: "Remove from \(playlistName)", image: UIImage(systemName: "minus.circle"), attributes: .destructive) { [weak self] _ in
                self?.removeFromPlaylist(track: track, name: playlistName)
            }
            actions.append(removeAction)
        }
        
        // 6. Delete Song
        let deleteAction = UIAction(title: "Delete Song", image: PlaybackIcon.trash.image(size: 17), attributes: .destructive) { [weak self] _ in
            self?.deleteTrack(track: track)
        }
        actions.append(deleteAction)
        
        let menu = UIMenu(title: track.title, children: actions)
        if #available(iOS 15.0, *) {
            menu.subtitle = track.artist
        }
        return menu
    }
    
    func makePlayerOptionsMenu() -> UIMenu {
        guard let track = currentPlaybackTrack() else {
            return UIMenu(title: "Options", children: [])
        }
        let index = filteredTracks.firstIndex { $0.url == track.url } ?? 0
        let existing = makeTrackContextMenu(for: track, at: index, isPlayer: true)
        return UIMenu(title: existing.title, children: [lyricsMenu()] + existing.children)
    }
    
    func updatePlayerOptionsMenu() {
        playerOptionsButton?.menu = makePlayerOptionsMenu()
    }
    
    func addTrackToPlaylist(track: Track, playlistName name: String) {
        var list = library.playlists[name] ?? []
        let filename = track.url.lastPathComponent
        if !list.contains(filename) {
            list.append(filename)
            library.playlists[name] = list
            savePlaylists()
            showToast(message: "Added to \(name)", success: true)
        } else {
            showToast(message: "Already in \(name)", success: false)
        }
    }
    
    func shareTrack(_ track: Track) {
        let shareVC = UIActivityViewController(activityItems: [track.url], applicationActivities: nil)
        present(shareVC, animated: true)
    }
    
    @objc func optionsTapped() {
        updatePlayerOptionsMenu()
    }
}
