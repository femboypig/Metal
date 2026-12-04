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
    func miniPlayerTrack() -> Track? {
        if let playing = currentPlaybackTrack() {
            return playing
        } else if let index = playback.index, currentQueue.indices.contains(index) {
            return currentQueue[index]
        } else if let lastFile = persistedSettings.lastTrackFile, let saved = library.tracks.first(where: { $0.url.lastPathComponent == lastFile }) {
            return saved
        } else {
            return filteredTracks.first ?? library.tracks.first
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
        let isFavorite = track.map { library.favorites.contains($0.url.lastPathComponent) } ?? false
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
        guard !library.tracks.isEmpty else {
            miniTitleLabel?.text = "No Tracks Loaded"
            miniArtistLabel?.text = "Import music files to begin"
            miniPlayPauseButton?.isEnabled = false
            updateMiniFavoriteButton(for: nil)
            miniPlayPauseButton?.setImage(PlaybackIcon.play.image(size: 22), for: .normal)
            miniPlayPauseButton?.accessibilityLabel = "Play"
            miniArtistLabel?.isHidden = false
            applyMiniPlayerColors(useArtworkBackground: false)
            miniPlayerView?.backgroundColor = Theme.miniPlayer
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
            miniPlayerView?.backgroundColor = Theme.miniPlayer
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

        let isPlaying = playback.audio?.isPlaying == true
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
                miniPlayerView?.backgroundColor = Theme.miniPlayer
            }
        }

    }

    private func applyMiniPlayerColors(useArtworkBackground: Bool) {
        miniTitleLabel?.textColor = useArtworkBackground ? .white : Theme.text
        miniArtistLabel?.textColor = useArtworkBackground
            ? UIColor.white.withAlphaComponent(0.68)
            : Theme.secondaryText
        let controlsColor = useArtworkBackground ? UIColor.white : Theme.text
        miniPlayPauseButton?.tintColor = controlsColor
        let isFavorite = miniPlayerTrack().map { library.favorites.contains($0.url.lastPathComponent) } ?? false
        miniFavoriteButton?.tintColor = isFavorite ? Theme.accent : controlsColor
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
