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
    var currentQueue: [Track] {
        if !playback.items.isEmpty {
            return playback.items
        }
        return !filteredTracks.isEmpty ? filteredTracks : library.tracks
    }

    func currentPlaybackTrack() -> Track? {
        guard let url = playback.audio?.url else { return nil }
        return library.tracks.first { $0.url == url }
    }

    // MARK: - Playback Core Engine

    func playTrackFromWidget(_ request: MetalWidgetPlaybackRequest) {
        let vibe = request.vibe.flatMap(Mode.init(rawValue:)) ?? .forYou
        let track = library.tracks.first { $0.url.lastPathComponent == request.filename }
        if let track {
            let signature = Track.fileSignature(for: track.url)
            if request.matches(fileSize: signature.fileSize, modificationDate: signature.modificationDate) {
                selectPulseVibe(vibe)
                recordManualSelection(for: track)
                activatePulseVibe(preferredTrack: track) { [weak self] in self?.setPlayerPresented(true) }
                return
            }
        }
        showToast(message: "That song is unavailable", success: false)
        openYourVibe(vibe, autoplay: true)
        scheduleWidgetRecommendationsPublish()
    }

    func playCurrentTrack(onStarted: (() -> Void)? = nil) {
        match.activation = nil
        playback.cancelLoad()
        cancelSleepFade()
        let queue = currentQueue
        guard let index = playback.index, queue.indices.contains(index) else { return }
        let track = queue[index]
        let savedPosition = persistedSettings.lastTrackFile == track.url.lastPathComponent
            ? persistedSettings.playbackPosition
            : 0
        Track.prepareArtwork(for: track.url)
        playback.load(track.url) { [weak self] prepared in
            guard let self else { return }
            let queue = self.currentQueue
            guard let index = self.playback.index, queue.indices.contains(index),
                  queue[index].url == track.url else { return }
            switch prepared {
            case let .success(audio):
                self.startPreparedTrack(audio, track: track, savedPosition: savedPosition, onStarted: onStarted)
            case let .failure(error):
                if let playing = self.playback.audio?.url,
                   let previous = queue.firstIndex(where: { $0.url == playing }) {
                    self.playback.index = previous
                }
                self.updateCarouselArtworks()
                self.applyCarouselLayout(isPlaying: self.playback.audio?.isPlaying == true, animated: false)
                print("Audio Player playback error: \(error)")
                self.showToast(message: "Playback failed", success: false)
            }
        }
    }

    private func startPreparedTrack(_ prepared: AVAudioPlayer, track: Track, savedPosition: TimeInterval,
                                    onStarted: (() -> Void)?) {
        guard playback.activate() else { return }
        playerHeaderLabel?.text = playback.context
        if playback.transition.isTransitioning { playback.transition.cancel(keeping: nil) }
        if let previousPlayer = playback.audio, history.currentID != nil {
            updateListeningTelemetry(with: previousPlayer)
            let progress = previousPlayer.duration > 0
                ? previousPlayer.currentTime / previousPlayer.duration
                : 0
            finishListeningTelemetry(
                completed: false,
                skipped: false,
                progress: progress,
                reason: history.pendingEnd
            )
        }
        guard playback.start(prepared, at: savedPosition) else {
            showToast(message: "Playback failed", success: false)
            return
        }
        match.startCustomizedVibe = false
        if lyricsVisible { loadLyrics(track: track) }
        startListeningTelemetry(for: track, resumed: (playback.audio?.currentTime ?? 0) > 1)
        playback.transition.prepare(track: track.url, knownBPM: audioVibeCache[track.url.lastPathComponent]?.profile.bpm)
        prepareUpcomingTrack()

        let playbackImpact = UIImpactFeedbackGenerator(style: .medium)
        playbackImpact.prepare()
        playbackImpact.impactOccurred()

        startTimer()

        // Full UI updating
        playPauseButton.setImage(PlaybackIcon.pause.image(size: 24), for: .normal)
        trackTitleLabel.text = track.title

        // Artist label handling (hiding if empty or unknown)
        if track.artist != "Unknown Artist" && !track.artist.isEmpty {
            artistLabel.text = track.artist
            artistLabel.isHidden = false
        } else {
            artistLabel.text = ""
            artistLabel.isHidden = true
        }

        updateCarouselArtworks(animated: false)

        let loadedDuration = playback.audio?.duration ?? track.duration
        progressSlider.maximumValue = Float(loadedDuration)
        progressSlider.value = Float(playback.audio?.currentTime ?? 0)
        elapsedLabel.text = formatTime(playback.audio?.currentTime ?? 0)
        remainingLabel.text = "-" + formatTime(max(0, loadedDuration - (playback.audio?.currentTime ?? 0)))

        startArtworkAnimation()
        updateNowPlayingInfo()
        refreshVisiblePlaybackRows()

        updateMiniPlayerUI()
        updatePlayerFavoriteButton()
        updateRemoteFavoriteCommand()
        updatePlayerTheme(with: track.presentationArtwork)
        updatePlayerOptionsMenu()
        savePlaybackState()
        onStarted?()
    }

    func playOrPause() {
        match.activation = nil
        if playback.isLoading {
            playback.cancelLoad()
            guard let playing = playback.audio?.url else { return }
            if let index = currentQueue.firstIndex(where: { $0.url == playing }) { playback.index = index }
        }
        guard let player = playback.audio else {
            let queue = currentQueue
            if !queue.isEmpty {
                if playback.index == nil {
                    playback.index = 0
                }
                playCurrentTrack()
            }
            return
        }

        let impact = UIImpactFeedbackGenerator(style: .medium)
        impact.prepare()
        impact.impactOccurred()

        if playback.transition.isTransitioning { playback.transition.cancel(keeping: player) }

        if player.isPlaying {
            updateListeningTelemetry(with: player)
            player.pause()
            indexCatalog.worker.setPlaybackTrack(nil)
            playback.progressTimer?.invalidate()
            savePlaybackState()
            stopArtworkAnimation()
            playPauseButton.setImage(PlaybackIcon.play.image(size: 24), for: .normal)
            playback.deactivateIfIdle()
        } else {
            guard playback.activate() else { return }
            cancelSleepFade()
            if history.currentID == nil, let track = currentPlaybackTrack() {
                startListeningTelemetry(for: track, resumed: true)
            }
            history.anchor(at: player.currentTime)
            player.play()
            indexCatalog.worker.setPlaybackTrack(player.url?.lastPathComponent)
            startTimer()
            startArtworkAnimation()
            playPauseButton.setImage(PlaybackIcon.pause.image(size: 24), for: .normal)
        }

        updateNowPlayingInfo()
        updateMiniPlayerUI()
    }

    // MARK: - Playback Queue Navigation

    func rebuildShuffleQueue() {
        playback.rebuildShuffleOrder(count: currentQueue.count, preservePlayed: isContinuousMix)
    }

    @objc func playNextTrack() {
        let queue = currentQueue
        guard !queue.isEmpty else { return }
        guard !isCarouselAnimating || isCommittingCoverSwipe else { return }

        if playback.transition.isTransitioning { playback.transition.cancel(keeping: playback.audio) }

        if let player = playback.audio, history.currentID != nil {
            updateListeningTelemetry(with: player)
            let reason: ListeningEndReason = history.pendingEnd == .dislike ? .dislike : (currentQueue.count > 1 ? .next : .selection)
            finishListeningTelemetry(completed: false, skipped: true,
                progress: player.duration > 0 ? player.currentTime / player.duration : 0, reason: reason)
        }
        ensureMixContinuation(minimumUpcoming: 0)
        if !lyricsVisible && !isCommittingCoverSwipe && isPlayerPageVisible && currentQueue.count > 1 {
            animateNextCoverIfVisible()
        }

        forcePlayNextTrack()
    }

    private func animateNextCoverIfVisible() {
        guard isPlayerPageVisible, !lyricsVisible, !isCarouselAnimating, !isCoverDragging,
              !UIAccessibility.isReduceMotionEnabled, getNextTrack() != nil else { return }
        updateCarouselArtworks()
        animateCarouselSlide(direction: .forward, incomingTrack: getTrackAfterNext())
    }

    func forcePlayNextTrack() {
        ensureMixContinuation(minimumUpcoming: 0)
        if isContinuousMix {
            guard let next = continuousNextIndex() else { stopAtMixEnd(); return }
            if playback.shuffle { playback.shufflePosition += 1 }
            playback.index = next
            playCurrentTrack()
            return
        }
        let queue = currentQueue
        guard !queue.isEmpty else { return }
        if playback.shuffle {
            if playback.shuffleOrder.isEmpty {
                rebuildShuffleQueue()
            }

            if playback.shufflePosition >= playback.shuffleOrder.count - 1 {
                if playback.repeats {
                    rebuildShuffleQueue()
                } else {
                    playback.shufflePosition = 0
                }
            } else {
                playback.shufflePosition += 1
            }

            if playback.shufflePosition < playback.shuffleOrder.count {
                playback.index = playback.shuffleOrder[playback.shufflePosition]
                playCurrentTrack()
            }
        } else {
            if let index = playback.index {
                playback.index = (index + 1) % queue.count
            } else {
                playback.index = 0
            }
            playCurrentTrack()
        }
    }

    func transitionToNextTrack() {
        ensureMixContinuation(minimumUpcoming: 0)
        let queue = currentQueue
        guard !queue.isEmpty, let currentPlayer = playback.audio else {
            forcePlayNextTrack()
            return
        }

        // Find next track index
        let nextIndex: Int
        if isContinuousMix {
            guard let next = continuousNextIndex() else { return }
            nextIndex = next
        } else if playback.shuffle {
            if playback.shuffleOrder.isEmpty {
                rebuildShuffleQueue()
            }
            var nextPos = playback.shufflePosition
            if nextPos >= playback.shuffleOrder.count - 1 {
                nextPos = 0
            } else {
                nextPos += 1
            }
            nextIndex = playback.shuffleOrder[nextPos]
        } else {
            if let index = playback.index {
                nextIndex = (index + 1) % queue.count
            } else {
                nextIndex = 0
            }
        }

        guard nextIndex < queue.count else {
            forcePlayNextTrack()
            return
        }

        let nextTrack = queue[nextIndex]
        guard let prepared = playback.takePrepared(nextTrack.url) else { return }
        _ = playback.transition.startTransition(from: currentPlayer, to: prepared, onPlayStarted: { [weak self] playerB in
            guard let self else { return }
            self.animateNextCoverIfVisible()
            self.updateListeningTelemetry(with: currentPlayer)
            let completedProgress = currentPlayer.duration > 0
                ? currentPlayer.currentTime / currentPlayer.duration
                : 1
            self.finishListeningTelemetry(completed: true, skipped: false, progress: completedProgress)
            self.playback.adopt(playerB)
            if self.lyricsVisible { self.loadLyrics(track: nextTrack) }
            self.playback.index = nextIndex
            self.playerHeaderLabel?.text = self.playback.context
            self.startListeningTelemetry(for: nextTrack, resumed: false)

            if self.playback.shuffle {
                if self.playback.shufflePosition >= self.playback.shuffleOrder.count - 1 {
                    self.playback.shufflePosition = 0
                } else {
                    self.playback.shufflePosition += 1
                }
            }

            // Full UI updating
            self.playPauseButton.setImage(PlaybackIcon.pause.image(size: 24), for: .normal)
            self.trackTitleLabel.text = nextTrack.title

            if nextTrack.artist != "Unknown Artist" && !nextTrack.artist.isEmpty {
                self.artistLabel.text = nextTrack.artist
                self.artistLabel.isHidden = false
            } else {
                self.artistLabel.text = ""
                self.artistLabel.isHidden = true
            }

            self.updateCarouselArtworks()

            self.progressSlider.maximumValue = Float(playerB.duration)
            self.progressSlider.value = 0

            self.startArtworkAnimation()
            self.updateNowPlayingInfo()
            self.refreshVisiblePlaybackRows()

            self.updateMiniPlayerUI()
            self.updatePlayerFavoriteButton()
            self.updateRemoteFavoriteCommand()
            self.updatePlayerTheme(with: nextTrack.presentationArtwork)
            self.playback.transition.prepare(track: nextTrack.url, knownBPM: self.audioVibeCache[nextTrack.url.lastPathComponent]?.profile.bpm)
            self.prepareUpcomingTrack()
            self.scheduleWidgetRecommendationsPublish()
        }, completion: { [weak self] playerB in
            guard let self, self.playback.audio === playerB else { return }
            self.updateNowPlayingInfo()
            self.ensureMixContinuation()
        })

    }

    @objc func playPreviousTrack() {
        history.pendingEnd = .previous
        let queue = currentQueue
        guard !queue.isEmpty else { return }
        guard !isCarouselAnimating || isCommittingCoverSwipe else { return }

        if playback.transition.isTransitioning { playback.transition.cancel(keeping: playback.audio) }

        if !lyricsVisible && !isCommittingCoverSwipe && isPlayerPageVisible && queue.count > 1 {
            let prevTrack = getPreviousTrack()
            let trackBeforePrev = getTrackBeforePrevious()
            if prevTrack != nil {
                animateCarouselSlide(direction: .backward, incomingTrack: trackBeforePrev)
            }
        }

        if playback.shuffle {
            if playback.shuffleOrder.isEmpty {
                rebuildShuffleQueue()
            }

            if playback.shufflePosition > 0 {
                playback.shufflePosition -= 1
            } else {
                playback.shufflePosition = playback.shuffleOrder.count - 1
            }

            if playback.shufflePosition < playback.shuffleOrder.count {
                playback.index = playback.shuffleOrder[playback.shufflePosition]
                playCurrentTrack()
            }
        } else {
            if let index = playback.index {
                playback.index = (index - 1 + queue.count) % queue.count
            } else {
                playback.index = 0
            }
            playCurrentTrack()
        }
    }

    // MARK: - Playback Timer & Actions

    func startTimer() {
        playback.progressTimer?.invalidate()
        let interval: TimeInterval = UIApplication.shared.applicationState == .active ? 0.1 : 1.0
        let timer = Timer(fire: Date().addingTimeInterval(interval), interval: interval, repeats: true) { [weak self] _ in
            self?.updatePlaybackProgress()
        }
        timer.tolerance = interval * 0.12
        RunLoop.main.add(timer, forMode: .common)
        playback.progressTimer = timer
    }

    func updatePlaybackProgress() {
        updateLyrics()
        if let deadline = playback.sleep.endDate, deadline <= Date() {
            stopPlaybackDueToSleepTimer()
        }
        guard let player = playback.audio, player.duration > 0 else { return }
        if history.currentID == nil, player.isPlaying, let track = currentPlaybackTrack() {
            startListeningTelemetry(for: track, resumed: true)
        }

        updateListeningTelemetry(with: player)

        if UIApplication.shared.applicationState == .active {
            let time = player.currentTime
            if !progressSlider.isTracking {
                progressSlider.value = Float(player.currentTime)
            }
            let elapsed = formatTime(time)
            let remaining = "-" + formatTime(player.duration - time)
            if elapsedLabel.text != elapsed { elapsedLabel.text = elapsed }
            if remainingLabel.text != remaining { remainingLabel.text = remaining }
        }

        let playbackBucket = Int(player.currentTime) / 30
        if playbackBucket != playback.savedBucket {
            playback.savedBucket = playbackBucket
            history.save()
            savePlaybackState()
        }

        if !playback.isLoading && !isCoverDragging && !isCarouselAnimating && !playback.sleep.isFading && !playback.repeats && player.duration - player.currentTime <= 7.0 && player.duration > 14.0 && !playback.transition.isTransitioning {
            transitionToNextTrack()
        }
    }

    @objc func sliderValueChanging(_ sender: UISlider) {
        elapsedLabel.text = formatTime(TimeInterval(sender.value))
        if let player = playback.audio {
            remainingLabel.text = "-" + formatTime(player.duration - TimeInterval(sender.value))
        }
    }

    @objc func sliderFinishedChanging(_ sender: UISlider) {
        seek(to: TimeInterval(sender.value))
    }

    func seek(to requestedTime: TimeInterval) {
        guard let player = playback.audio, player.duration > 0 else { return }
        if playback.transition.isTransitioning { playback.transition.cancel(keeping: player) }

        updateListeningTelemetry(with: player)

        let position = min(max(0, requestedTime), player.duration)
        let previous = player.currentTime
        history.seek(from: previous, to: position)
        player.currentTime = position
        updateLyrics()
        progressSlider.value = Float(position)
        elapsedLabel.text = formatTime(position)
        remainingLabel.text = "-" + formatTime(max(0, player.duration - position))
        savePlaybackState()
        updateNowPlayingInfo()
    }

    @objc func playPauseTapped() {
        playOrPause()
    }

    @objc func shuffleTapped() {
        playback.shuffle.toggle()
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
    }

    @objc func repeatTapped() {
        playback.repeats.toggle()
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
    }

    @objc func dismissPlayerTapped() {
        setPlayerPresented(false)
    }

    @objc func dislikeTapped() {
        let impact = UIImpactFeedbackGenerator(style: .medium)
        impact.impactOccurred()
        history.pendingEnd = .dislike
        playNextTrack()
        showToast(message: "We’ll play less like this", success: true)
    }

    @objc func deviceButtonTapped() {
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
        if let picker = view.viewWithTag(8801) as? AVRoutePickerView {
            for subview in picker.subviews {
                if let btn = subview as? UIButton {
                    btn.sendActions(for: .touchUpInside)
                    return
                }
            }
        }
    }

    @objc func shareButtonTapped() {
        let queue = currentQueue
        guard let track = currentPlaybackTrack() ?? (playback.index.flatMap { queue.indices.contains($0) ? queue[$0] : nil }) else { return }
        let shareVC = UIActivityViewController(activityItems: [track.url], applicationActivities: nil)
        present(shareVC, animated: true)
    }

    @objc func queueButtonTapped() {
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
        presentQueueSheet()
    }

    @objc func volumeSliderChanged(_ sender: UISlider) {
        playback.audio?.volume = sender.value
    }

    func updatePlaybackButtons() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let activeColor = UIColor(red: 0.85, green: 0.36, blue: 0.22, alpha: 1.0)
        let inactiveColor = isDark ? UIColor.white.withAlphaComponent(0.4) : UIColor(red: 0.55, green: 0.55, blue: 0.60, alpha: 0.6)
        shuffleButton?.tintColor = playback.shuffle ? activeColor : inactiveColor
        repeatButton?.setImage((playback.repeats ? PlaybackIcon.repeatOne : .repeatAll).image(size: 20), for: .normal)
        repeatButton?.accessibilityLabel = playback.repeats ? "Repeat song" : "Repeat off"
        repeatButton?.tintColor = playback.repeats ? activeColor : inactiveColor
        updateWavePlayingState()
    }

    func pulseColor(for track: Track) -> UIColor {
        if let cached = pulseArtworkColors[track.url] { return cached }
        let dark = traitCollection.userInterfaceStyle == .dark
        let color = track.presentationArtwork?.extractPlayerPalette(isDark: dark).waveColor
            ?? Palette.placeholder(seed: track.title, isDark: dark).waveColor
        pulseArtworkColors[track.url] = color
        return color
    }


    func updatePlayerTheme(with artwork: UIImage?) {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let queue = currentQueue
        let trackTitle: String? = {
            if let current = currentPlaybackTrack() {
                return current.title
            }
            if let index = playback.index, index < queue.count {
                return queue[index].title
            }
            return nil
        }()

        let palette: Palette
        if let art = artwork {
            palette = art.extractPlayerPalette(isDark: isDark)
        } else {
            palette = Palette.placeholder(seed: trackTitle, isDark: isDark)
        }

        pulseArtworkColors.removeAll()
        currentDominantColor = palette.topColor
        myWaveView?.setThemeColor(palette.waveColor)

        CATransaction.begin()
        CATransaction.setAnimationDuration(0.5)
        playerGradientLayer?.colors = [palette.topColor.cgColor, palette.bottomColor.cgColor]
        CATransaction.commit()

        updatePlayerControlsTheme(isDark: isDark)

    }

    // MARK: - AVAudioPlayerDelegate

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard playback.audio === player else { return }
        if playback.sleep.isFading {
            finishSleepTimerStop(for: player)
            return
        }
        updateListeningTelemetry(with: player)
        finishListeningTelemetry(completed: flag, skipped: false, progress: 1, reason: flag ? .completed : .failure)
        guard !playback.isLoading else { return }
        if playback.repeats {
            player.currentTime = 0
            savePlaybackState()
            playCurrentTrack()
        } else {
            playNextTrack()
        }
    }

    func prepareUpcomingTrack() {
        ensureMixContinuation()
        let queue = currentQueue
        guard let index = playback.index,
              !queue.isEmpty else { return }

        let nextIndex: Int
        if isContinuousMix {
            guard let next = continuousNextIndex() else {
                playback.discardPreparation()
                return
            }
            nextIndex = next
        } else if playback.shuffle, !playback.shuffleOrder.isEmpty {
            nextIndex = playback.shuffleOrder[(playback.shufflePosition + 1) % playback.shuffleOrder.count]
        } else {
            nextIndex = (index + 1) % queue.count
        }
        guard nextIndex < queue.count else { return }
        let url = queue[nextIndex].url
        Track.preheatArtwork(for: [url])
        playback.prepare(url)
    }

    @objc func trackArtworkDidLoad(_ notification: Notification) {
        guard let url = notification.userInfo?["url"] as? URL else { return }
        pulseArtworkColors.removeValue(forKey: url)
        if miniPlayerTrack()?.url == url { updateMiniPlayerUI() }
        let pendingArtworkURL = !playback.isLoading ? nil : playback.index.flatMap { index in
            currentQueue.indices.contains(index) ? currentQueue[index].url : nil
        }
        if !isCarouselAnimating && !isCoverDragging &&
            (playback.audio?.url == url || pendingArtworkURL == url || getPreviousTrack()?.url == url || getNextTrack()?.url == url) {
            updateCarouselArtworks()
        }
        if let track = currentPlaybackTrack(), track.url == url, let artwork = track.cachedArtwork {
            updatePlayerTheme(with: artwork)
            updateNowPlayingInfo()
        }
    }
}
