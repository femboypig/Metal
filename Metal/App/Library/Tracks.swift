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
    func toggleFavorite(track: Track) {
        let filename = track.url.lastPathComponent
        if library.favorites.contains(filename) {
            library.favorites.remove(filename)
        } else {
            library.favorites.insert(filename)
        }
        history.favorite(filename, added: library.favorites.contains(filename))
        updateDetailTargets()
        UserDefaults.standard.set(Array(library.favorites), forKey: "Metal_Favorites")
        saveSettings()
        publishWidgetRecommendations()
        tableView.reloadData()

        if activeFilter == .favorites {
            filterTracks()
        }
        updatePlayerFavoriteButton()
        updateRemoteFavoriteCommand()
        if activeFilter == .all, library.collection == .rediscover { filterTracks() }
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
        let isFavorite = track.map { library.favorites.contains($0.url.lastPathComponent) } ?? false
        let icon: PlaybackIcon = isFavorite ? .heartFilled : .heartOutline
        playerFavoriteButton?.setImage(icon.image(size: 24), for: .normal)
        playerFavoriteButton?.isEnabled = track != nil
        playerFavoriteButton?.accessibilityTraits = isFavorite ? [.button, .selected] : .button
        playerFavoriteButton?.accessibilityLabel = isFavorite ? "Remove from Favorites" : "Add to Favorites"
        playerFavoriteButton?.tintColor = isFavorite ? Theme.accent : Theme.text
    }

    func removeFromPlaylist(track: Track, name: String) {
        var list = library.playlists[name] ?? []
        let filename = track.url.lastPathComponent
        if let idx = list.firstIndex(of: filename) {
            list.remove(at: idx)
            library.playlists[name] = list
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
        let playingURL = playback.audio?.url
        // Queue indices can differ from library indices after a remix.
        if playingURL == track.url {
            if let player = playback.audio {
                updateListeningTelemetry(with: player)
                finishListeningTelemetry(completed: false, skipped: false,
                    progress: player.duration > 0 ? player.currentTime / player.duration : 0, reason: .selection)
            }
            cancelSleepFade()
            playback.stop()
            playback.index = nil
        }

        playback.items.removeAll { $0.url == track.url }
        if let playingURL, playingURL != track.url {
            playback.index = playback.items.firstIndex { $0.url == playingURL }
        }
        if playback.shuffle { rebuildShuffleQueue() }
        try? FileManager.default.removeItem(at: track.url)
        loadLocalTracks()
        showToast(message: "Removed song from shelf", success: true)
    }
}
