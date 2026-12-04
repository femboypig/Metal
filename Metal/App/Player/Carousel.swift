import Design
import Match
import Player
import Library
import Core
import Bridge
import UIKit
import AVFoundation
import MediaPlayer
import AVKit

extension ViewController {
    func getPreviousTrack() -> Track? { playback.previous(in: currentQueue) }

    func getNextTrack() -> Track? {
        let queue = currentQueue
        return isContinuousMix ? continuousNextIndex().map { queue[$0] } : playback.next(in: queue)
    }

    func getTrackAfterNext() -> Track? {
        let queue = currentQueue
        return isContinuousMix ? continuousNextIndex(offset: 2).map { queue[$0] } : playback.afterNext(in: queue)
    }

    func getTrackBeforePrevious() -> Track? { playback.beforePrevious(in: currentQueue) }

    func updateCarouselArtworks(animated: Bool = false, preview: (url: URL, image: UIImage)? = nil) {
        guard isViewLoaded, !isCarouselAnimating else { return }

        let queue = currentQueue
        let currentTrack: Track?
        if playback.isLoading, let idx = playback.index, queue.indices.contains(idx) {
            currentTrack = queue[idx]
        } else if let current = currentPlaybackTrack() {
            currentTrack = current
        } else if let idx = playback.index, idx >= 0, idx < queue.count {
            currentTrack = queue[idx]
        } else {
            currentTrack = nil
        }

        let prevTrack = getPreviousTrack()
        let nextTrack = getNextTrack()

        let applyImages = {
            let loadedArtwork = currentTrack?.presentationArtwork
            let previewArtwork = currentTrack?.url == preview?.url ? preview?.image : nil
            self.coverImageView?.setArtwork(currentTrack?.cachedArtwork ?? previewArtwork ?? loadedArtwork,
                seed: currentTrack?.title, trackURL: currentTrack?.url)
            if let prev = prevTrack {
                self.leftCoverCard?.isHidden = false
                self.leftCoverImageView?.setArtwork(prev.presentationArtwork, seed: prev.title, trackURL: prev.url)
            } else {
                self.leftCoverCard?.isHidden = true
            }

            if let next = nextTrack {
                self.rightCoverCard?.isHidden = false
                self.rightCoverImageView?.setArtwork(next.presentationArtwork, seed: next.title, trackURL: next.url)
            } else {
                self.rightCoverCard?.isHidden = true
            }
        }

        if animated, let container = coverCarouselContainer {
            UIView.transition(with: container, duration: 0.28, options: [.transitionCrossDissolve, .allowUserInteraction], animations: {
                applyImages()
            }, completion: nil)
        } else {
            applyImages()
        }
    }

    func applyCarouselLayout(isPlaying: Bool, animated: Bool) {
        guard isViewLoaded, !isCarouselAnimating, !isCoverDragging,
              let coverArtCard = coverArtCard,
              let leftCoverCard = leftCoverCard,
              let rightCoverCard = rightCoverCard else { return }

        let baseCardSize: CGFloat = 264
        let playingScale: CGFloat = 1.18
        let gap: CGFloat = 16

        let baseOffset = baseCardSize + gap
        let expansion = (baseCardSize * (playingScale - 1.0)) / 2.0

        let leftTargetTransform: CGAffineTransform
        let rightTargetTransform: CGAffineTransform
        let centerTargetTransform: CGAffineTransform
        let centerShadowRadius: CGFloat
        let centerShadowOpacity: Float

        if isPlaying {
            centerTargetTransform = CGAffineTransform(scaleX: playingScale, y: playingScale)
            leftTargetTransform = CGAffineTransform(translationX: -(baseOffset + expansion), y: 0)
            rightTargetTransform = CGAffineTransform(translationX: (baseOffset + expansion), y: 0)
            centerShadowRadius = 20
            centerShadowOpacity = 0.40
        } else {
            centerTargetTransform = .identity
            leftTargetTransform = CGAffineTransform(translationX: -baseOffset, y: 0)
            rightTargetTransform = CGAffineTransform(translationX: baseOffset, y: 0)
            centerShadowRadius = 12
            centerShadowOpacity = 0.28
        }

        let updates = {
            coverArtCard.transform = centerTargetTransform
            leftCoverCard.transform = leftTargetTransform
            rightCoverCard.transform = rightTargetTransform
            coverArtCard.layer.shadowRadius = centerShadowRadius
            coverArtCard.layer.shadowOpacity = centerShadowOpacity
            coverArtCard.alpha = 1.0
            self.coverDimOverlay?.alpha = 0.0
            leftCoverCard.alpha = self.leftCoverImageView?.image == nil ? 1 : 0.55
            self.leftCoverDimOverlay?.alpha = 1.0
            rightCoverCard.alpha = self.rightCoverImageView?.image == nil ? 1 : 0.55
            self.rightCoverDimOverlay?.alpha = 1.0
        }

        if animated {
            UIView.animate(
                withDuration: 0.45,
                delay: 0,
                usingSpringWithDamping: 0.82,
                initialSpringVelocity: 0.2,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: updates
            )
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updates()
            CATransaction.commit()
        }
    }

    enum CarouselSlideDirection {
        case forward
        case backward
    }

    func animateCarouselSlide(direction: CarouselSlideDirection, incomingTrack: Track?, commitsSwipe: Bool = false) {
        guard isViewLoaded,
              let container = coverCarouselContainer,
              let coverArtCard = coverArtCard,
              let leftCoverCard = leftCoverCard,
              let rightCoverCard = rightCoverCard else { return }

        isCarouselAnimating = true

        let screenWidth = page2?.bounds.width ?? (view.bounds.width > 0 ? view.bounds.width : UIScreen.main.bounds.width)
        let baseCardSize: CGFloat = 264
        let playingScale: CGFloat = 1.18
        let gap: CGFloat = 16

        let baseOffset = baseCardSize + gap
        let expansion = (baseCardSize * (playingScale - 1.0)) / 2.0
        let isPlaying = commitsSwipe || playback.audio?.isPlaying == true
        let sideOffset = isPlaying ? (baseOffset + expansion) : baseOffset
        let centerScale: CGFloat = isPlaying ? playingScale : 1.0

        let incomingCard = UIView()
        incomingCard.backgroundColor = .clear
        incomingCard.layer.cornerRadius = 18
        incomingCard.layer.cornerCurve = .continuous
        incomingCard.layer.borderWidth = 0.5
        incomingCard.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        incomingCard.layer.shadowColor = UIColor.black.cgColor
        incomingCard.layer.shadowOpacity = 0.25
        incomingCard.layer.shadowRadius = 12
        incomingCard.layer.shadowOffset = CGSize(width: 0, height: 6)
        incomingCard.clipsToBounds = false
        incomingCard.layer.zPosition = 1

        let containerWidth = container.bounds.width > 0 ? container.bounds.width : screenWidth
        let containerHeight = container.bounds.height > 0 ? container.bounds.height : 336
        incomingCard.frame = CGRect(
            x: (containerWidth - baseCardSize) / 2.0,
            y: (containerHeight - baseCardSize) / 2.0,
            width: baseCardSize,
            height: baseCardSize
        )

        let incomingImageView = GlassArtworkImageView(frame: CGRect(x: 0, y: 0, width: baseCardSize, height: baseCardSize))
        incomingImageView.contentMode = .scaleAspectFill
        incomingImageView.layer.cornerRadius = 18
        incomingImageView.layer.cornerCurve = .continuous
        incomingImageView.clipsToBounds = true
        incomingImageView.setArtwork(incomingTrack?.presentationArtwork, seed: incomingTrack?.title)
        let targetTrack = direction == .forward ? getNextTrack() : getPreviousTrack()
        incomingCard.addSubview(incomingImageView)

        let incomingDim = UIView(frame: CGRect(x: 0, y: 0, width: baseCardSize, height: baseCardSize))
        incomingDim.backgroundColor = UIColor.black.withAlphaComponent(0.20)
        incomingDim.layer.cornerRadius = 18
        incomingDim.layer.cornerCurve = .continuous
        incomingDim.clipsToBounds = true
        incomingCard.addSubview(incomingDim)

        container.addSubview(incomingCard)

        let remaining = max(1, sideOffset - abs(coverArtCard.transform.tx))
        let duration: TimeInterval = commitsSwipe ? max(0.16, 0.32 * Double(remaining / sideOffset)) : 0.38
        let releaseSpeed: CGFloat = commitsSwipe ? min(3, abs(coverReleaseVelocity) / remaining) : 0.2
        switch direction {
        case .forward:
            incomingCard.alpha = 0.0
            incomingCard.transform = CGAffineTransform(translationX: sideOffset + baseCardSize, y: 0)

            rightCoverCard.layer.zPosition = 3
            coverArtCard.layer.zPosition = 2
            leftCoverCard.layer.zPosition = 1

            UIView.animate(
                withDuration: duration,
                delay: 0,
                usingSpringWithDamping: 0.88,
                initialSpringVelocity: releaseSpeed,
                options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState],
                animations: {
                    leftCoverCard.transform = CGAffineTransform(translationX: -(sideOffset + baseCardSize), y: 0)
                    leftCoverCard.alpha = 0.0

                    coverArtCard.transform = CGAffineTransform(translationX: -sideOffset, y: 0)
                    coverArtCard.alpha = self.coverImageView?.image == nil ? 1 : 0.55
                    self.coverDimOverlay?.alpha = 1.0
                    coverArtCard.layer.shadowRadius = 12
                    coverArtCard.layer.shadowOpacity = 0.25

                    rightCoverCard.transform = CGAffineTransform(scaleX: centerScale, y: centerScale)
                    rightCoverCard.alpha = 1.0
                    self.rightCoverDimOverlay?.alpha = 0.0
                    rightCoverCard.layer.shadowRadius = isPlaying ? 20 : 12
                    rightCoverCard.layer.shadowOpacity = isPlaying ? 0.40 : 0.28

                    incomingCard.transform = CGAffineTransform(translationX: sideOffset, y: 0)
                    incomingCard.alpha = incomingTrack == nil ? 0 : (incomingImageView.image == nil ? 1 : 0.55)
                },
                completion: { [weak self] _ in
                    guard let self else { return }
                    // Commit file access, telemetry and audio only after the covers have settled.
                    // Keep carousel writes locked until the preview is exchanged for the selected track.
                    if commitsSwipe {
                        self.isCommittingCoverSwipe = true
                        if direction == .forward { self.playNextTrack() }
                        else { self.playPreviousTrack() }
                        self.isCommittingCoverSwipe = false
                    }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)

                    incomingCard.removeFromSuperview()
                    self.coverArtCard.layer.zPosition = 2
                    self.leftCoverCard.layer.zPosition = 1
                    self.rightCoverCard.layer.zPosition = 1
                    self.isCarouselAnimating = false
                    let preview = targetTrack.flatMap { track in self.rightCoverImageView.image.map { (track.url, $0) } }
                    self.updateCarouselArtworks(preview: preview)
                    self.applyCarouselLayout(isPlaying: self.playback.audio?.isPlaying == true, animated: false)

                    CATransaction.commit()
                    self.ensureMixContinuation()
                }
            )

        case .backward:
            incomingCard.alpha = 0.0
            incomingCard.transform = CGAffineTransform(translationX: -(sideOffset + baseCardSize), y: 0)

            leftCoverCard.layer.zPosition = 3
            coverArtCard.layer.zPosition = 2
            rightCoverCard.layer.zPosition = 1

            UIView.animate(
                withDuration: duration,
                delay: 0,
                usingSpringWithDamping: 0.88,
                initialSpringVelocity: releaseSpeed,
                options: [.curveEaseInOut, .allowUserInteraction, .beginFromCurrentState],
                animations: {
                    rightCoverCard.transform = CGAffineTransform(translationX: sideOffset + baseCardSize, y: 0)
                    rightCoverCard.alpha = 0.0

                    coverArtCard.transform = CGAffineTransform(translationX: sideOffset, y: 0)
                    coverArtCard.alpha = self.coverImageView?.image == nil ? 1 : 0.55
                    self.coverDimOverlay?.alpha = 1.0
                    coverArtCard.layer.shadowRadius = 12
                    coverArtCard.layer.shadowOpacity = 0.25

                    leftCoverCard.transform = CGAffineTransform(scaleX: centerScale, y: centerScale)
                    leftCoverCard.alpha = 1.0
                    self.leftCoverDimOverlay?.alpha = 0.0
                    leftCoverCard.layer.shadowRadius = isPlaying ? 20 : 12
                    leftCoverCard.layer.shadowOpacity = isPlaying ? 0.40 : 0.28

                    incomingCard.transform = CGAffineTransform(translationX: -sideOffset, y: 0)
                    incomingCard.alpha = incomingTrack == nil ? 0 : (incomingImageView.image == nil ? 1 : 0.55)
                },
                completion: { [weak self] _ in
                    guard let self else { return }
                    // Commit file access, telemetry and audio only after the covers have settled.
                    // Keep carousel writes locked until the preview is exchanged for the selected track.
                    if commitsSwipe {
                        self.isCommittingCoverSwipe = true
                        if direction == .forward { self.playNextTrack() }
                        else { self.playPreviousTrack() }
                        self.isCommittingCoverSwipe = false
                    }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)

                    incomingCard.removeFromSuperview()
                    self.coverArtCard.layer.zPosition = 2
                    self.leftCoverCard.layer.zPosition = 1
                    self.rightCoverCard.layer.zPosition = 1
                    self.isCarouselAnimating = false
                    let preview = targetTrack.flatMap { track in self.leftCoverImageView.image.map { (track.url, $0) } }
                    self.updateCarouselArtworks(preview: preview)
                    self.applyCarouselLayout(isPlaying: self.playback.audio?.isPlaying == true, animated: false)

                    CATransaction.commit()
                    self.ensureMixContinuation()
                }
            )
        }
    }
}
