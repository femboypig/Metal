import MatchUI
import Design
import Audio
import Match
import Player
import Library
import UIKit
import AVKit
import Metal
import MetalKit

extension ViewController {
    func setupUI() {
        view.backgroundColor = Theme.background

        page1 = UIView()
        page2 = UIView()
        page2.clipsToBounds = true
        for container in [page1!, page2!] {
            container.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(container)
            NSLayoutConstraint.activate([
                container.topAnchor.constraint(equalTo: view.topAnchor),
                container.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                container.trailingAnchor.constraint(equalTo: view.trailingAnchor)
            ])
        }
        let tapGesture = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        tapGesture.cancelsTouchesInView = false
        view.addGestureRecognizer(tapGesture)
        playerSlidingSurface = UIView()
        playerSlidingSurface.translatesAutoresizingMaskIntoConstraints = false
        page2.addSubview(playerSlidingSurface)
        NSLayoutConstraint.activate([
            playerSlidingSurface.topAnchor.constraint(equalTo: page2.topAnchor),
            playerSlidingSurface.bottomAnchor.constraint(equalTo: page2.bottomAnchor),
            playerSlidingSurface.leadingAnchor.constraint(equalTo: page2.leadingAnchor),
            playerSlidingSurface.trailingAnchor.constraint(equalTo: page2.trailingAnchor)
        ])
        setupPage1Library()
        setupPage2NowPlaying()
        setupLyrics()
        setupPlayerPresentation()
    }

    func updateCardBorders() {
        let border = Theme.border.resolvedColor(with: traitCollection).cgColor
        bottomPanel?.backgroundColor = Theme.card
        bottomPanel?.layer.borderColor = border
        floatingFiltersContainer?.layer.borderColor = border
        searchBar?.searchTextField.backgroundColor = Theme.card
        searchBar?.searchTextField.layer.borderColor = border

        miniPlayerView?.layer.borderColor = border
        miniCoverCard?.layer.borderColor = border
        miniPlayPauseButton?.layer.borderColor = border
        activeSheetView?.layer.borderColor = border

        playerGradientLayer?.frame = page2?.bounds ?? .zero

        let dark = traitCollection.userInterfaceStyle == .dark
        let coverBorder = dark ? UIColor.white.withAlphaComponent(0.12) : UIColor.black.withAlphaComponent(0.08)
        coverArtCard?.layer.borderColor = coverBorder.cgColor
        leftCoverCard?.layer.borderColor = coverBorder.cgColor
        rightCoverCard?.layer.borderColor = coverBorder.cgColor
        updatePlayerForeground()
    }
}
