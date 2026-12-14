import Design
import Library
import UIKit

private extension Foreground.RGB {
    init?(_ color: CGColor) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let components = color.converted(to: space, intent: .defaultIntent, options: nil)?.components,
              components.count >= 3 else { return nil }
        self.init(Double(components[0]), Double(components[1]), Double(components[2]))
    }

    var color: UIColor {
        UIColor(red: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: 1)
    }
}

struct PlayerColors {
    let gradient: Foreground.Gradient
    let bands: Foreground.Bands
    let foreground: Foreground

    init(gradient: Foreground.Gradient, bands: Foreground.Bands) {
        self.gradient = gradient
        self.bands = bands
        self.foreground = Foreground(gradient: gradient, bands: bands,
            accent: Foreground.RGB(Theme.accent.cgColor) ?? Foreground.RGB(0, 0, 0))
    }
}

extension ViewController {
    func updatePlayerForeground() {
        guard let layer = playerGradientLayer, layer.bounds.height > 0,
              let surface = playerSlidingSurface,
              let stops = layer.colors as? [CGColor],
              let top = stops.first.flatMap(Foreground.RGB.init),
              let bottom = stops.last.flatMap(Foreground.RGB.init) else { return }

        func band(_ view: UIView?, fallback: Double, height: CGFloat? = nil) -> ClosedRange<Double> {
            guard let view, view.bounds.height > 0 else { return fallback...fallback }
            // Use the layout positions while the player is moving to and from
            // the mini-player. The foreground belongs to the settled player.
            var center = view.bounds.midY
            var node = view
            while node !== surface {
                guard let parent = node.superview else { return fallback...fallback }
                center += node.center.y - node.bounds.midY
                node = parent
            }
            let half = (height ?? view.bounds.height) / 2
            let start = Double((center - half - layer.frame.minY) / layer.bounds.height)
            let end = Double((center + half - layer.frame.minY) / layer.bounds.height)
            return start...end
        }

        let gradient = Foreground.Gradient(top: top, bottom: bottom)
        let elapsed = band(elapsedLabel, fallback: 0.77)
        let remaining = band(remainingLabel, fallback: 0.77)
        let bands = Foreground.Bands(
            header: band(playerTransitionHeader, fallback: 0.10),
            title: band(trackTitleLabel, fallback: 0.65),
            artist: band(artistLabel, fallback: 0.68),
            favorite: band(playerFavoriteButton, fallback: 0.65),
            progress: band(progressSlider, fallback: 0.74, height: 10),
            time: min(elapsed.lowerBound, remaining.lowerBound)...max(elapsed.upperBound, remaining.upperBound),
            controls: band(playerMainControls, fallback: 0.83),
            footer: band(playerTransitionFooter, fallback: 0.94))
        if let current = playerColors, current.gradient == gradient && current.bands == bands {
            updatePlayerHeaderShade(current.foreground.headerShade, bottom: bands.header.upperBound)
            return
        }

        let colors = PlayerColors(gradient: gradient, bands: bands)
        let palette = colors.foreground
        let statusChanged = playerColors?.foreground.lightStatus != palette.lightStatus
        let thumbChanged = playerColors?.foreground.progress != palette.progress
        playerColors = colors
        updatePlayerHeaderShade(palette.headerShade, bottom: bands.header.upperBound)

        playerHeaderLabel?.textColor = palette.header.color
        playerDismissButton?.tintColor = palette.headerIcon.color
        playerOptionsButton?.tintColor = palette.headerIcon.color
        trackTitleLabel?.textColor = palette.title.color
        artistLabel?.textColor = palette.artist.color
        progressSlider?.minimumTrackTintColor = palette.progress.color
        progressSlider?.maximumTrackTintColor = palette.track.color
        if thumbChanged { progressSlider?.setThumbImage(sliderThumb(color: palette.progress.color), for: .normal) }
        elapsedLabel?.textColor = palette.time.color
        remainingLabel?.textColor = palette.time.color
        playerPrevButton?.tintColor = palette.transport.color
        playerNextButton?.tintColor = palette.transport.color
        playPauseButton?.backgroundColor = palette.playFill.color
        playPauseButton?.tintColor = palette.playIcon.color
        playerDeviceButton?.tintColor = palette.footer.color
        playerShareButton?.tintColor = palette.footer.color
        playerQueueButton?.tintColor = palette.footer.color
        updatePlayerToggleColors()
        let favorite = currentPlaybackTrack().map { library.favorites.contains($0.url.lastPathComponent) } ?? false
        updatePlayerFavoriteColor(isFavorite: favorite)
        if statusChanged && playerPresentationTarget == 1 { setNeedsStatusBarAppearanceUpdate() }
    }

    private func updatePlayerHeaderShade(_ alpha: Double, bottom: Double) {
        guard let shade = playerHeaderShade, let gradient = playerGradientLayer, gradient.bounds.height > 0 else { return }
        let edge = min(gradient.bounds.height, max(0, CGFloat(bottom) * gradient.bounds.height))
        let height = max(1, min(gradient.bounds.height, edge + 58))
        let frame = CGRect(x: 0, y: 0, width: gradient.bounds.width, height: height)
        let opacity = Float(alpha)
        let stop = NSNumber(value: Double(edge / height))
        guard shade.frame != frame || shade.opacity != opacity || shade.locations?[1] != stop else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = frame
        shade.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        shade.locations = [0, stop, 1]
        shade.opacity = opacity
        CATransaction.commit()
    }

    func updatePlayerToggleColors() {
        guard let palette = playerColors?.foreground.toggle else { return }
        shuffleButton?.tintColor = (playback.shuffle ? palette.active : palette.inactive).color
        repeatButton?.tintColor = (playback.repeats ? palette.active : palette.inactive).color
    }

    func updatePlayerFavoriteColor(isFavorite: Bool) {
        guard let palette = playerColors?.foreground.favorite else { return }
        playerFavoriteButton?.tintColor = (isFavorite ? palette.active : palette.inactive).color
    }

    private func sliderThumb(color: UIColor) -> UIImage {
        let size = CGSize(width: 10, height: 10)
        return UIGraphicsImageRenderer(size: size).image { context in
            context.cgContext.setFillColor(color.cgColor)
            context.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size))
        }
    }
}
