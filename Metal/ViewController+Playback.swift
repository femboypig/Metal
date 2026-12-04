import Library
#if canImport(Core)
import Core
#endif
import Bridge
//
//  ViewController+Playback.swift
//  Metal
//

import UIKit
import AVFoundation
import MediaPlayer
import AVKit

extension ViewController {

    // MARK: - Core Audio Setup

    func configureAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
            UIApplication.shared.beginReceivingRemoteControlEvents()
        } catch {
            print("Failed to configure Audio Session: \(error)")
        }
    }

    @discardableResult
    func activateAudioSessionIfNeeded() -> Bool {
        guard !isAudioSessionActive else { return true }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            isAudioSessionActive = true
            return true
        } catch {
            print("Failed to activate Audio Session: \(error)")
            return false
        }
    }

    func deactivateAudioSessionIfIdle() {
        guard isAudioSessionActive, audioPlayer?.isPlaying != true else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            isAudioSessionActive = false
        } catch {
            print("Failed to deactivate Audio Session: \(error)")
        }
    }

    func setupRemoteCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.removeTarget(nil)
        commandCenter.pauseCommand.removeTarget(nil)
        commandCenter.togglePlayPauseCommand.removeTarget(nil)
        commandCenter.nextTrackCommand.removeTarget(nil)
        commandCenter.previousTrackCommand.removeTarget(nil)
        commandCenter.changePlaybackPositionCommand.removeTarget(nil)
        commandCenter.likeCommand.removeTarget(nil)

        commandCenter.playCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            DispatchQueue.main.async {
                if self.audioPlayer?.isPlaying != true { self.playOrPause() }
            }
            return .success
        }
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            guard let self, self.audioPlayer != nil else { return .noSuchContent }
            DispatchQueue.main.async {
                if self.audioPlayer?.isPlaying == true { self.playOrPause() }
            }
            return .success
        }
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            DispatchQueue.main.async { self.playOrPause() }
            return .success
        }
        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            guard let self, !self.currentQueue.isEmpty else { return .noSuchContent }
            DispatchQueue.main.async { self.playNextTrack() }
            return .success
        }
        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            guard let self, !self.currentQueue.isEmpty else { return .noSuchContent }
            DispatchQueue.main.async { self.playPreviousTrack() }
            return .success
        }
        commandCenter.changePlaybackPositionCommand.isEnabled = true
        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self,
                  let positionEvent = event as? MPChangePlaybackPositionCommandEvent,
                  self.audioPlayer != nil else { return .noSuchContent }
            DispatchQueue.main.async {
                self.seek(to: positionEvent.positionTime)
            }
            return .success
        }

        commandCenter.likeCommand.isEnabled = false
        commandCenter.likeCommand.localizedTitle = "Favorite"
        commandCenter.likeCommand.localizedShortTitle = "Favorite"
        commandCenter.likeCommand.addTarget { [weak self] _ in
            guard let self, self.currentPlaybackTrack() != nil else { return .noSuchContent }
            DispatchQueue.main.async {
                guard let track = self.currentPlaybackTrack() else { return }
                self.toggleFavorite(track: track)
            }
            return .success
        }
    }

    var currentQueue: [Track] {
        if !playbackQueue.isEmpty {
            return playbackQueue
        }
        return !filteredTracks.isEmpty ? filteredTracks : library.tracks
    }

    func currentPlaybackTrack() -> Track? {
        guard let url = audioPlayer?.url else { return nil }
        return library.tracks.first { $0.url == url }
    }

    func updateRemoteFavoriteCommand() {
        let command = MPRemoteCommandCenter.shared().likeCommand
        guard let track = currentPlaybackTrack() else {
            command.isActive = false
            command.isEnabled = false
            return
        }
        command.isEnabled = true
        command.isActive = library.favorites.contains(track.url.lastPathComponent)
    }

    // MARK: - Playback Core Engine

    func playTrackFromWidget(_ request: MetalWidgetPlaybackRequest) {
        let vibe = request.vibe.flatMap(PulseVibe.init(rawValue:)) ?? .forYou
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
        pulseActivationRequest = nil
        cancelPendingPlaybackLoad()
        cancelSleepFade()
        let queue = currentQueue
        guard let index = currentTrackIndex, queue.indices.contains(index) else { return }
        let track = queue[index]
        let savedPosition = persistedSettings.lastTrackFile == track.url.lastPathComponent
            ? persistedSettings.playbackPosition
            : 0
        if let ready = preparedPlayer, preparedPlayerURL == track.url {
            preparedPlayer = nil
            preparedPlayerURL = nil
            startPreparedTrack(ready, track: track, savedPosition: savedPosition, onStarted: onStarted)
            return
        }

        let request = UUID()
        playbackLoadRequest = request
        playbackPreparationGeneration += 1
        preparedPlayer = nil
        preparedPlayerURL = nil
        Track.prepareArtwork(for: track.url)
        let load = DispatchWorkItem { [weak self] in
            let prepared = Result {
                let player = try AVAudioPlayer(contentsOf: track.url)
                player.prepareToPlay()
                return player
            }
            DispatchQueue.main.async {
                guard let self, self.playbackLoadRequest == request else { return }
                self.cancelPendingPlaybackLoad()
                let queue = self.currentQueue
                guard let index = self.currentTrackIndex, queue.indices.contains(index),
                      queue[index].url == track.url else { return }
                switch prepared {
                case let .success(player):
                    self.startPreparedTrack(player, track: track, savedPosition: savedPosition, onStarted: onStarted)
                case let .failure(error):
                    if let playing = self.audioPlayer?.url,
                       let previous = queue.firstIndex(where: { $0.url == playing }) {
                        self.currentTrackIndex = previous
                    }
                    self.updateCarouselArtworks()
                    self.applyCarouselLayout(isPlaying: self.audioPlayer?.isPlaying == true, animated: false)
                    print("Audio Player playback error: \(error)")
                    self.showToast(message: "Playback failed", success: false)
                }
            }
        }
        pendingPlaybackLoad = load
        playbackLoadQueue.async(execute: load)
    }

    func cancelPendingPlaybackLoad() {
        playbackLoadRequest = nil
        pendingPlaybackLoad?.cancel()
        pendingPlaybackLoad = nil
    }

    private func startPreparedTrack(_ prepared: AVAudioPlayer, track: Track, savedPosition: TimeInterval,
                                    onStarted: (() -> Void)?) {
        guard activateAudioSessionIfNeeded() else { return }
        playerHeaderLabel?.text = currentPlaybackContext
        if aidj.isTransitioning { aidj.cancel(keeping: nil) }
        if let previousPlayer = audioPlayer, telemetrySessionFilename != nil {
            updateListeningTelemetry(with: previousPlayer)
            let progress = previousPlayer.duration > 0
                ? previousPlayer.currentTime / previousPlayer.duration
                : 0
            finishListeningTelemetry(
                completed: false,
                skipped: false,
                progress: progress,
                reason: pendingListeningEndReason
            )
        }
        audioPlayer?.stop()
        audioPlayer = prepared
        prepared.delegate = self
        prepared.currentTime = savedPosition < prepared.duration - 1
            ? min(max(0, savedPosition), prepared.duration)
            : 0
        lastSavedPlaybackBucket = Int(prepared.currentTime) / 30
        guard prepared.play() else {
            audioPlayer = nil
            showToast(message: "Playback failed", success: false)
            return
        }
        if lyricsVisible { loadLyrics(track: track) }
        startListeningTelemetry(for: track, resumed: (audioPlayer?.currentTime ?? 0) > 1)
        aidj.prepare(track: track.url, knownBPM: audioVibeCache[track.url.lastPathComponent]?.profile.bpm)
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

        let loadedDuration = audioPlayer?.duration ?? track.duration
        progressSlider.maximumValue = Float(loadedDuration)
        progressSlider.value = Float(audioPlayer?.currentTime ?? 0)
        elapsedLabel.text = formatTime(audioPlayer?.currentTime ?? 0)
        remainingLabel.text = "-" + formatTime(max(0, loadedDuration - (audioPlayer?.currentTime ?? 0)))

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
        pulseActivationRequest = nil
        if playbackLoadRequest != nil {
            cancelPendingPlaybackLoad()
            guard let playing = audioPlayer?.url else { return }
            if let index = currentQueue.firstIndex(where: { $0.url == playing }) { currentTrackIndex = index }
        }
        guard let player = audioPlayer else {
            let queue = currentQueue
            if !queue.isEmpty {
                if currentTrackIndex == nil {
                    currentTrackIndex = 0
                }
                playCurrentTrack()
            }
            return
        }

        let impact = UIImpactFeedbackGenerator(style: .medium)
        impact.prepare()
        impact.impactOccurred()

        if aidj.isTransitioning { aidj.cancel(keeping: player) }

        if player.isPlaying {
            updateListeningTelemetry(with: player)
            player.pause()
            intelligenceIndexer.setPlaybackTrack(nil)
            updateTimer?.invalidate()
            savePlaybackState()
            stopArtworkAnimation()
            playPauseButton.setImage(PlaybackIcon.play.image(size: 24), for: .normal)
            deactivateAudioSessionIfIdle()
        } else {
            guard activateAudioSessionIfNeeded() else { return }
            cancelSleepFade()
            if telemetrySessionFilename == nil, let track = currentPlaybackTrack() {
                startListeningTelemetry(for: track, resumed: true)
            }
            telemetryLastPlaybackTime = player.currentTime
            telemetryLastUptime = ProcessInfo.processInfo.systemUptime
            player.play()
            intelligenceIndexer.setPlaybackTrack(player.url?.lastPathComponent)
            startTimer()
            startArtworkAnimation()
            playPauseButton.setImage(PlaybackIcon.pause.image(size: 24), for: .normal)
        }

        updateNowPlayingInfo()
        updateMiniPlayerUI()
    }

    // MARK: - Playback Queue Navigation

    func rebuildShuffleQueue() {
        let count = currentQueue.count
        guard count > 0 else { return }
        if isContinuousMix, let index = currentTrackIndex, index >= 0, index < count {
            shuffledIndices = Array(0...index) + Array((index + 1)..<count).shuffled()
            shuffledPosition = index
            return
        }

        var indices = Array(0..<count)
        if let currentIdx = currentTrackIndex, currentIdx < count {
            indices.remove(at: currentIdx)
            indices.shuffle()
            shuffledIndices = [currentIdx] + indices
            shuffledPosition = 0
        } else {
            indices.shuffle()
            shuffledIndices = indices
            shuffledPosition = 0
        }
    }

    @objc func playNextTrack() {
        let queue = currentQueue
        guard !queue.isEmpty else { return }
        guard !isCarouselAnimating || isCommittingCoverSwipe else { return }

        if aidj.isTransitioning { aidj.cancel(keeping: audioPlayer) }

        if let player = audioPlayer, telemetrySessionFilename != nil {
            updateListeningTelemetry(with: player)
            let reason: ListeningEndReason = pendingListeningEndReason == .dislike ? .dislike : (currentQueue.count > 1 ? .next : .selection)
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
            if isShuffleEnabled { shuffledPosition += 1 }
            currentTrackIndex = next
            playCurrentTrack()
            return
        }
        let queue = currentQueue
        guard !queue.isEmpty else { return }
        if isShuffleEnabled {
            if shuffledIndices.isEmpty {
                rebuildShuffleQueue()
            }

            if shuffledPosition >= shuffledIndices.count - 1 {
                if isRepeatEnabled {
                    rebuildShuffleQueue()
                } else {
                    shuffledPosition = 0
                }
            } else {
                shuffledPosition += 1
            }

            if shuffledPosition < shuffledIndices.count {
                currentTrackIndex = shuffledIndices[shuffledPosition]
                playCurrentTrack()
            }
        } else {
            if let index = currentTrackIndex {
                currentTrackIndex = (index + 1) % queue.count
            } else {
                currentTrackIndex = 0
            }
            playCurrentTrack()
        }
    }

    func transitionToNextTrack() {
        ensureMixContinuation(minimumUpcoming: 0)
        let queue = currentQueue
        guard !queue.isEmpty, let currentPlayer = audioPlayer else {
            forcePlayNextTrack()
            return
        }

        // Find next track index
        let nextIndex: Int
        if isContinuousMix {
            guard let next = continuousNextIndex() else { return }
            nextIndex = next
        } else if isShuffleEnabled {
            if shuffledIndices.isEmpty {
                rebuildShuffleQueue()
            }
            var nextPos = shuffledPosition
            if nextPos >= shuffledIndices.count - 1 {
                nextPos = 0
            } else {
                nextPos += 1
            }
            nextIndex = shuffledIndices[nextPos]
        } else {
            if let index = currentTrackIndex {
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
        guard let prepared = preparedPlayer, preparedPlayerURL == nextTrack.url else { return }
        preparedPlayer = nil
        preparedPlayerURL = nil
        _ = aidj.startTransition(from: currentPlayer, to: prepared, onPlayStarted: { [weak self] playerB in
            guard let self else { return }
            self.animateNextCoverIfVisible()
            self.updateListeningTelemetry(with: currentPlayer)
            let completedProgress = currentPlayer.duration > 0
                ? currentPlayer.currentTime / currentPlayer.duration
                : 1
            self.finishListeningTelemetry(completed: true, skipped: false, progress: completedProgress)
            self.audioPlayer = playerB
            if self.lyricsVisible { self.loadLyrics(track: nextTrack) }
            self.audioPlayer?.delegate = self
            self.currentTrackIndex = nextIndex
            self.playerHeaderLabel?.text = self.currentPlaybackContext
            self.startListeningTelemetry(for: nextTrack, resumed: false)

            if self.isShuffleEnabled {
                if self.shuffledPosition >= self.shuffledIndices.count - 1 {
                    self.shuffledPosition = 0
                } else {
                    self.shuffledPosition += 1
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
            self.aidj.prepare(track: nextTrack.url, knownBPM: self.audioVibeCache[nextTrack.url.lastPathComponent]?.profile.bpm)
            self.prepareUpcomingTrack()
            self.scheduleWidgetRecommendationsPublish()
        }, completion: { [weak self] playerB in
            guard let self, self.audioPlayer === playerB else { return }
            self.updateNowPlayingInfo()
            self.ensureMixContinuation()
        })

    }

    @objc func playPreviousTrack() {
        pendingListeningEndReason = .previous
        let queue = currentQueue
        guard !queue.isEmpty else { return }
        guard !isCarouselAnimating || isCommittingCoverSwipe else { return }

        if aidj.isTransitioning { aidj.cancel(keeping: audioPlayer) }

        if !lyricsVisible && !isCommittingCoverSwipe && isPlayerPageVisible && queue.count > 1 {
            let prevTrack = getPreviousTrack()
            let trackBeforePrev = getTrackBeforePrevious()
            if prevTrack != nil {
                animateCarouselSlide(direction: .backward, incomingTrack: trackBeforePrev)
            }
        }

        if isShuffleEnabled {
            if shuffledIndices.isEmpty {
                rebuildShuffleQueue()
            }

            if shuffledPosition > 0 {
                shuffledPosition -= 1
            } else {
                shuffledPosition = shuffledIndices.count - 1
            }

            if shuffledPosition < shuffledIndices.count {
                currentTrackIndex = shuffledIndices[shuffledPosition]
                playCurrentTrack()
            }
        } else {
            if let index = currentTrackIndex {
                currentTrackIndex = (index - 1 + queue.count) % queue.count
            } else {
                currentTrackIndex = 0
            }
            playCurrentTrack()
        }
    }

    // MARK: - Playback Timer & Actions

    func startTimer() {
        updateTimer?.invalidate()
        let interval: TimeInterval = UIApplication.shared.applicationState == .active ? 0.1 : 1.0
        let timer = Timer(fire: Date().addingTimeInterval(interval), interval: interval, repeats: true) { [weak self] _ in
            self?.updatePlaybackProgress()
        }
        timer.tolerance = interval * 0.12
        RunLoop.main.add(timer, forMode: .common)
        updateTimer = timer
    }

    func updatePlaybackProgress() {
        updateLyrics()
        if let deadline = sleepTimerEndDate, deadline <= Date() {
            stopPlaybackDueToSleepTimer()
        }
        guard let player = audioPlayer, player.duration > 0 else { return }
        if telemetrySessionFilename == nil, player.isPlaying, let track = currentPlaybackTrack() {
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
        if playbackBucket != lastSavedPlaybackBucket {
            lastSavedPlaybackBucket = playbackBucket
            saveListeningTelemetry()
            savePlaybackState()
        }

        if playbackLoadRequest == nil && !isCoverDragging && !isCarouselAnimating && sleepFadeTimer == nil && !isRepeatEnabled && player.duration - player.currentTime <= 7.0 && player.duration > 14.0 && !aidj.isTransitioning {
            transitionToNextTrack()
        }
    }

    @objc func sliderValueChanging(_ sender: UISlider) {
        elapsedLabel.text = formatTime(TimeInterval(sender.value))
        if let player = audioPlayer {
            remainingLabel.text = "-" + formatTime(player.duration - TimeInterval(sender.value))
        }
    }

    @objc func sliderFinishedChanging(_ sender: UISlider) {
        seek(to: TimeInterval(sender.value))
    }

    func seek(to requestedTime: TimeInterval) {
        guard let player = audioPlayer, player.duration > 0 else { return }
        if aidj.isTransitioning { aidj.cancel(keeping: player) }

        updateListeningTelemetry(with: player)

        let position = min(max(0, requestedTime), player.duration)
        let previous = player.currentTime
        if telemetrySessionFilename != nil, abs(position - previous) >= 1 {
            if intelligenceSeeks.count < 48 {
                intelligenceSeeks.append(ListeningSeek(from: previous, to: position))
            }
            // Only count material recently heard in this session. Seeking over
            // an interval and jumping back must not create positive evidence.
            let heardFrom = max(intelligenceContinuousPlaybackStart, previous - 45)
            intelligenceReplayTarget = position < previous - 2 && position >= heardFrom
                ? ListeningRange(start: position, end: previous) : nil
            intelligenceContinuousPlaybackStart = position
        }
        player.currentTime = position
        updateLyrics()
        telemetryLastPlaybackTime = position
        telemetryLastUptime = ProcessInfo.processInfo.systemUptime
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
        isShuffleEnabled.toggle()
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
    }

    @objc func repeatTapped() {
        isRepeatEnabled.toggle()
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
    }

    @objc func dismissPlayerTapped() {
        setPlayerPresented(false)
    }

    @objc func dislikeTapped() {
        let impact = UIImpactFeedbackGenerator(style: .medium)
        impact.impactOccurred()
        pendingListeningEndReason = .dislike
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
        guard let track = currentPlaybackTrack() ?? (currentTrackIndex.flatMap { queue.indices.contains($0) ? queue[$0] : nil }) else { return }
        let shareVC = UIActivityViewController(activityItems: [track.url], applicationActivities: nil)
        present(shareVC, animated: true)
    }

    @objc func queueButtonTapped() {
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
        presentQueueSheet()
    }

    @objc func volumeSliderChanged(_ sender: UISlider) {
        audioPlayer?.volume = sender.value
    }

    func updatePlaybackButtons() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        let activeColor = UIColor(red: 0.85, green: 0.36, blue: 0.22, alpha: 1.0)
        let inactiveColor = isDark ? UIColor.white.withAlphaComponent(0.4) : UIColor(red: 0.55, green: 0.55, blue: 0.60, alpha: 0.6)
        shuffleButton?.tintColor = isShuffleEnabled ? activeColor : inactiveColor
        repeatButton?.setImage((isRepeatEnabled ? PlaybackIcon.repeatOne : .repeatAll).image(size: 20), for: .normal)
        repeatButton?.accessibilityLabel = isRepeatEnabled ? "Repeat song" : "Repeat off"
        repeatButton?.tintColor = isRepeatEnabled ? activeColor : inactiveColor
        updateWavePlayingState()
    }

    struct PlayerArtworkPalette {
        let topColor: UIColor
        let bottomColor: UIColor
        let waveColor: UIColor
    }

    func fallbackPalette(for trackTitle: String?, isDark: Bool) -> PlayerArtworkPalette {
        let colors = ArtworkPlaceholderPalette(seed: trackTitle, isDark: isDark)
        return PlayerArtworkPalette(topColor: colors.top, bottomColor: colors.bottom, waveColor: colors.accent)
    }

    func pulseColor(for track: Track) -> UIColor {
        if let cached = pulseArtworkColors[track.url] { return cached }
        let dark = traitCollection.userInterfaceStyle == .dark
        let color = track.presentationArtwork?.extractPlayerPalette(isDark: dark).waveColor
            ?? fallbackPalette(for: track.title, isDark: dark).waveColor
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
            if let index = currentTrackIndex, index < queue.count {
                return queue[index].title
            }
            return nil
        }()

        let palette: PlayerArtworkPalette
        if let art = artwork {
            palette = art.extractPlayerPalette(isDark: isDark)
        } else {
            palette = fallbackPalette(for: trackTitle, isDark: isDark)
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
        guard audioPlayer === player else { return }
        if sleepFadeTimer != nil {
            finishSleepTimerStop(for: player)
            return
        }
        updateListeningTelemetry(with: player)
        finishListeningTelemetry(completed: flag, skipped: false, progress: 1, reason: flag ? .completed : .failure)
        guard playbackLoadRequest == nil else { return }
        if isRepeatEnabled {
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
        guard let index = currentTrackIndex,
              !queue.isEmpty else { return }

        let nextIndex: Int
        if isContinuousMix {
            guard let next = continuousNextIndex() else {
                playbackPreparationGeneration += 1
                preparedPlayer = nil
                preparedPlayerURL = nil
                return
            }
            nextIndex = next
        } else if isShuffleEnabled, !shuffledIndices.isEmpty {
            nextIndex = shuffledIndices[(shuffledPosition + 1) % shuffledIndices.count]
        } else {
            nextIndex = (index + 1) % queue.count
        }
        guard nextIndex < queue.count else { return }
        let url = queue[nextIndex].url
        Track.preheatArtwork(for: [url])
        guard preparedPlayerURL != url else { return }

        playbackPreparationGeneration += 1
        let generation = playbackPreparationGeneration
        playbackPreparationQueue.async { [weak self] in
            guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
            player.prepareToPlay()
            DispatchQueue.main.async {
                guard let self,
                      generation == self.playbackPreparationGeneration,
                      self.audioPlayer?.url != url else { return }
                self.preparedPlayer = player
                self.preparedPlayerURL = url
            }
        }
    }

    @objc func trackArtworkDidLoad(_ notification: Notification) {
        guard let url = notification.userInfo?["url"] as? URL else { return }
        pulseArtworkColors.removeValue(forKey: url)
        if miniPlayerTrack()?.url == url { updateMiniPlayerUI() }
        let pendingArtworkURL = playbackLoadRequest == nil ? nil : currentTrackIndex.flatMap { index in
            currentQueue.indices.contains(index) ? currentQueue[index].url : nil
        }
        if !isCarouselAnimating && !isCoverDragging &&
            (audioPlayer?.url == url || pendingArtworkURL == url || getPreviousTrack()?.url == url || getNextTrack()?.url == url) {
            updateCarouselArtworks()
        }
        if let track = currentPlaybackTrack(), track.url == url, let artwork = track.cachedArtwork {
            updatePlayerTheme(with: artwork)
            updateNowPlayingInfo()
        }
    }

    // MARK: - Cover Art Carousel

    func getPreviousTrack() -> Track? {
        let queue = currentQueue
        guard !queue.isEmpty else { return nil }
        if isShuffleEnabled {
            guard !shuffledIndices.isEmpty else { return nil }
            if shuffledPosition > 0 {
                let idx = shuffledIndices[shuffledPosition - 1]
                if idx < queue.count { return queue[idx] }
            } else if isRepeatEnabled && shuffledIndices.count > 1 {
                let idx = shuffledIndices[shuffledIndices.count - 1]
                if idx < queue.count { return queue[idx] }
            }
            return nil
        } else {
            guard let idx = currentTrackIndex else { return nil }
            if idx > 0 && idx - 1 < queue.count {
                return queue[idx - 1]
            } else if isRepeatEnabled && queue.count > 1 {
                return queue[queue.count - 1]
            }
            return nil
        }
    }

    func getNextTrack() -> Track? {
        let queue = currentQueue
        guard !queue.isEmpty else { return nil }
        if isContinuousMix { return continuousNextIndex().map { queue[$0] } }
        if isShuffleEnabled {
            guard !shuffledIndices.isEmpty else { return nil }
            if shuffledPosition < shuffledIndices.count - 1 {
                let idx = shuffledIndices[shuffledPosition + 1]
                if idx < queue.count { return queue[idx] }
            } else if isRepeatEnabled && shuffledIndices.count > 1 {
                let idx = shuffledIndices[0]
                if idx < queue.count { return queue[idx] }
            }
            return nil
        } else {
            guard let idx = currentTrackIndex else {
                return queue.first
            }
            if idx < queue.count - 1 {
                return queue[idx + 1]
            } else if isRepeatEnabled && queue.count > 1 {
                return queue[0]
            }
            return nil
        }
    }

    func getTrackAfterNext() -> Track? {
        let queue = currentQueue
        guard !queue.isEmpty else { return nil }
        if isContinuousMix { return continuousNextIndex(offset: 2).map { queue[$0] } }
        if isShuffleEnabled {
            guard !shuffledIndices.isEmpty else { return nil }
            if shuffledPosition < shuffledIndices.count - 2 {
                let idx = shuffledIndices[shuffledPosition + 2]
                if idx < queue.count { return queue[idx] }
            } else if isRepeatEnabled && queue.count >= 2 {
                let wrappedPos = (shuffledPosition + 2) % shuffledIndices.count
                let idx = shuffledIndices[wrappedPos]
                if idx < queue.count { return queue[idx] }
            }
            return nil
        } else {
            guard let idx = currentTrackIndex else { return nil }
            if idx < queue.count - 2 {
                return queue[idx + 2]
            } else if isRepeatEnabled && queue.count >= 2 {
                let wrappedIdx = (idx + 2) % queue.count
                return queue[wrappedIdx]
            }
            return nil
        }
    }

    func getTrackBeforePrevious() -> Track? {
        let queue = currentQueue
        guard !queue.isEmpty else { return nil }
        if isShuffleEnabled {
            guard !shuffledIndices.isEmpty else { return nil }
            if shuffledPosition >= 2 {
                let idx = shuffledIndices[shuffledPosition - 2]
                if idx < queue.count { return queue[idx] }
            } else if isRepeatEnabled && queue.count >= 2 {
                let wrappedPos = (shuffledPosition - 2 + shuffledIndices.count) % shuffledIndices.count
                let idx = shuffledIndices[wrappedPos]
                if idx < queue.count { return queue[idx] }
            }
            return nil
        } else {
            guard let idx = currentTrackIndex else { return nil }
            if idx >= 2 && idx - 2 < queue.count {
                return queue[idx - 2]
            } else if isRepeatEnabled && queue.count >= 2 {
                let wrappedIdx = (idx - 2 + queue.count) % queue.count
                return queue[wrappedIdx]
            }
            return nil
        }
    }

    func updateCarouselArtworks(animated: Bool = false, preview: (url: URL, image: UIImage)? = nil) {
        guard isViewLoaded, !isCarouselAnimating else { return }

        let queue = currentQueue
        let currentTrack: Track?
        if playbackLoadRequest != nil, let idx = currentTrackIndex, queue.indices.contains(idx) {
            currentTrack = queue[idx]
        } else if let current = currentPlaybackTrack() {
            currentTrack = current
        } else if let idx = currentTrackIndex, idx >= 0, idx < queue.count {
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
        let isPlaying = commitsSwipe || audioPlayer?.isPlaying == true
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
                    self.applyCarouselLayout(isPlaying: self.audioPlayer?.isPlaying == true, animated: false)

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
                    self.applyCarouselLayout(isPlaying: self.audioPlayer?.isPlaying == true, animated: false)

                    CATransaction.commit()
                    self.ensureMixContinuation()
                }
            )
        }
    }
}

fileprivate extension UIImage {

    func extractPlayerPalette(isDark: Bool) -> ViewController.PlayerArtworkPalette {
        let width = 36
        let height = 36
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return defaultMonochromePalette(isDark: isDark, avgLuminance: 0.5)
        }

        UIGraphicsPushContext(context)
        draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        UIGraphicsPopContext()

        guard let data = context.data else {
            return defaultMonochromePalette(isDark: isDark, avgLuminance: 0.5)
        }
        let ptr = data.bindMemory(to: UInt8.self, capacity: width * height * 4)

        var totalValidPixels = 0
        var sumLuminance: CGFloat = 0
        var sumR: CGFloat = 0
        var sumG: CGFloat = 0
        var sumB: CGFloat = 0
        var sumSat: CGFloat = 0

        var darkPixelsCount = 0
        var lightNeutralCount = 0
        var neutralCount = 0
        var chromaticCount = 0

        let numBins = 16
        var binCounts = [Int](repeating: 0, count: numBins)
        var binSumR = [CGFloat](repeating: 0, count: numBins)
        var binSumG = [CGFloat](repeating: 0, count: numBins)
        var binSumB = [CGFloat](repeating: 0, count: numBins)
        var binSumSat = [CGFloat](repeating: 0, count: numBins)
        var binSumBr = [CGFloat](repeating: 0, count: numBins)

        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let alpha = CGFloat(ptr[offset + 3]) / 255.0
                if alpha < 0.5 { continue }

                let r = CGFloat(ptr[offset]) / 255.0
                let g = CGFloat(ptr[offset + 1]) / 255.0
                let b = CGFloat(ptr[offset + 2]) / 255.0

                let luminance = 0.299 * r + 0.587 * g + 0.114 * b
                let color = UIColor(red: r, green: g, blue: b, alpha: 1.0)
                var h: CGFloat = 0, s: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
                color.getHue(&h, saturation: &s, brightness: &br, alpha: &a)

                totalValidPixels += 1
                sumLuminance += luminance
                sumR += r
                sumG += g
                sumB += b
                sumSat += s

                let isDarkPixel = br < 0.18 || luminance < 0.16
                let isLightPixel = br > 0.82 && s < 0.22
                let isNeutralPixel = s < 0.16

                if isDarkPixel { darkPixelsCount += 1 }
                if isLightPixel { lightNeutralCount += 1 }
                if isNeutralPixel || isDarkPixel || isLightPixel { neutralCount += 1 }

                if s >= 0.18 && br >= 0.14 && br <= 0.96 {
                    chromaticCount += 1
                    var bin = Int(h * CGFloat(numBins))
                    if bin >= numBins { bin = numBins - 1 }
                    binCounts[bin] += 1
                    binSumR[bin] += r
                    binSumG[bin] += g
                    binSumB[bin] += b
                    binSumSat[bin] += s
                    binSumBr[bin] += br
                }
            }
        }

        guard totalValidPixels > 0 else {
            return defaultMonochromePalette(isDark: isDark, avgLuminance: 0.5)
        }

        let totalF = CGFloat(totalValidPixels)
        let avgLuminance = sumLuminance / totalF
        let avgR = sumR / totalF
        let avgG = sumG / totalF
        let avgB = sumB / totalF
        let darkFraction = CGFloat(darkPixelsCount) / totalF
        let lightFraction = CGFloat(lightNeutralCount) / totalF
        let neutralFraction = CGFloat(neutralCount) / totalF
        let chromaticFraction = CGFloat(chromaticCount) / totalF

        struct ColorCluster {
            let hue: CGFloat
            let saturation: CGFloat
            let brightness: CGFloat
            let fraction: CGFloat
            let score: CGFloat
        }

        var clusters: [ColorCluster] = []
        for i in 0..<numBins {
            let count = binCounts[i]
            guard count > 0 else { continue }
            let frac = CGFloat(count) / totalF
            let meanS = binSumSat[i] / CGFloat(count)
            let meanBr = binSumBr[i] / CGFloat(count)
            let meanH = (CGFloat(i) + 0.5) / CGFloat(numBins)

            let score = frac * 2.5 + meanS * 1.2 + (1.0 - abs(meanBr - 0.55)) * 0.5
            clusters.append(ColorCluster(
                hue: meanH,
                saturation: meanS,
                brightness: meanBr,
                fraction: frac,
                score: score
            ))
        }

        clusters.sort { $0.score > $1.score }

        // --- CASE 1: Pure or near-monochrome artwork (White cover, Black cover, Grayscale) ---
        let primaryCluster = clusters.first
        let isMonochrome = chromaticFraction < 0.06 || (primaryCluster?.fraction ?? 0) < 0.04 || neutralFraction >= 0.88

        if isMonochrome {
            return makeMonochromePalette(isDark: isDark, avgLuminance: avgLuminance, avgR: avgR, avgG: avgG, avgB: avgB)
        }

        guard let primary = primaryCluster else {
            return makeMonochromePalette(isDark: isDark, avgLuminance: avgLuminance, avgR: avgR, avgG: avgG, avgB: avgB)
        }

        // --- CASE 2: Dark Artwork with Small Accent (e.g. 80% black with a bit of red/blue/yellow) ---
        if darkFraction >= 0.60 && primary.fraction < 0.35 {
            let accentWeight = min(max(primary.fraction / 0.35, 0.25), 0.75)
            let sDark = min(max(primary.saturation * accentWeight * 1.25, 0.48), 0.70)
            let bDark = min(max(primary.brightness * 0.48, 0.18), 0.28)

            if isDark {
                let top = UIColor(hue: primary.hue, saturation: sDark, brightness: bDark, alpha: 1.0)
                let bottom = UIColor(hue: primary.hue, saturation: sDark * 0.45, brightness: 0.065, alpha: 1.0)
                let wave = UIColor(hue: primary.hue, saturation: min(primary.saturation * 1.1, 0.95), brightness: 0.85, alpha: 1.0)
                return ViewController.PlayerArtworkPalette(topColor: top, bottomColor: bottom, waveColor: wave)
            } else {
                let sLight = min(max(primary.saturation * 0.55, 0.38), 0.60)
                let top = UIColor(hue: primary.hue, saturation: sLight, brightness: 0.93, alpha: 1.0)
                let bottom = UIColor(hue: primary.hue, saturation: sLight * 0.38, brightness: 0.97, alpha: 1.0)
                let wave = UIColor(hue: primary.hue, saturation: min(primary.saturation, 0.90), brightness: 0.75, alpha: 1.0)
                return ViewController.PlayerArtworkPalette(topColor: top, bottomColor: bottom, waveColor: wave)
            }
        }

        // --- CASE 3: Light/White Artwork with a Colored Accent (e.g. White cover with colored logo/art) ---
        if lightFraction >= 0.50 && primary.fraction < 0.35 {
            let accentWeight = min(max(primary.fraction / 0.35, 0.30), 0.80)
            let sDark = min(max(primary.saturation * accentWeight * 1.15, 0.48), 0.70)
            let bDark = min(max(primary.brightness * 0.55, 0.22), 0.35)

            if isDark {
                let top = UIColor(hue: primary.hue, saturation: sDark, brightness: bDark, alpha: 1.0)
                let bottom = UIColor(hue: primary.hue, saturation: sDark * 0.40, brightness: 0.07, alpha: 1.0)
                let wave = UIColor(hue: primary.hue, saturation: min(primary.saturation * 1.05, 0.92), brightness: 0.85, alpha: 1.0)
                return ViewController.PlayerArtworkPalette(topColor: top, bottomColor: bottom, waveColor: wave)
            } else {
                let sLight = min(max(primary.saturation * 0.52, 0.38), 0.58)
                let top = UIColor(hue: primary.hue, saturation: sLight, brightness: 0.93, alpha: 1.0)
                let bottom = UIColor(hue: primary.hue, saturation: sLight * 0.35, brightness: 0.97, alpha: 1.0)
                let wave = UIColor(hue: primary.hue, saturation: min(primary.saturation, 0.88), brightness: 0.75, alpha: 1.0)
                return ViewController.PlayerArtworkPalette(topColor: top, bottomColor: bottom, waveColor: wave)
            }
        }

        // --- CASE 4: Truly Colorful / Chromatic Artwork ---
        let secondary = clusters.dropFirst().first { other in
            let hueDiff = abs(other.hue - primary.hue)
            let circularDiff = min(hueDiff, 1.0 - hueDiff)
            return circularDiff >= 0.08 && other.fraction >= 0.08
        }

        if isDark {
            let s = min(max(primary.saturation * 1.05, 0.62), 0.92)
            let b = min(max(primary.brightness * 0.82, 0.34), 0.55)
            let top = UIColor(hue: primary.hue, saturation: s, brightness: b, alpha: 1.0)

            let bottom: UIColor
            if let sec = secondary {
                let s2 = min(max(sec.saturation * 0.60, 0.35), 0.55)
                let b2 = min(max(sec.brightness * 0.22, 0.07), 0.14)
                bottom = UIColor(hue: sec.hue, saturation: s2, brightness: b2, alpha: 1.0)
            } else {
                bottom = UIColor(hue: primary.hue, saturation: min(s * 0.60, 0.45), brightness: 0.085, alpha: 1.0)
            }

            let wave = UIColor(hue: primary.hue, saturation: min(primary.saturation * 1.10, 0.96), brightness: 0.88, alpha: 1.0)
            return ViewController.PlayerArtworkPalette(topColor: top, bottomColor: bottom, waveColor: wave)
        } else {
            let s = min(max(primary.saturation * 0.68, 0.45), 0.72)
            let top = UIColor(hue: primary.hue, saturation: s, brightness: 0.92, alpha: 1.0)

            let bottom: UIColor
            if let sec = secondary {
                let s2 = min(max(sec.saturation * 0.40, 0.22), 0.42)
                bottom = UIColor(hue: sec.hue, saturation: s2, brightness: 0.96, alpha: 1.0)
            } else {
                bottom = UIColor(hue: primary.hue, saturation: min(s * 0.45, 0.30), brightness: 0.965, alpha: 1.0)
            }

            let wave = UIColor(hue: primary.hue, saturation: min(primary.saturation, 0.90), brightness: 0.75, alpha: 1.0)
            return ViewController.PlayerArtworkPalette(topColor: top, bottomColor: bottom, waveColor: wave)
        }
    }

    private func makeMonochromePalette(isDark: Bool, avgLuminance: CGFloat, avgR: CGFloat, avgG: CGFloat, avgB: CGFloat) -> ViewController.PlayerArtworkPalette {
        let isLightArtwork = avgLuminance > 0.60
        let isWarm = avgR > avgB + 0.03
        let isCool = avgB > avgR + 0.03

        if isDark {
            if isLightArtwork {
                let top: UIColor
                if isWarm {
                    top = UIColor(red: 0.20, green: 0.19, blue: 0.18, alpha: 1.0)
                } else if isCool {
                    top = UIColor(red: 0.17, green: 0.19, blue: 0.23, alpha: 1.0)
                } else {
                    top = UIColor(red: 0.18, green: 0.18, blue: 0.20, alpha: 1.0)
                }
                let bottom = UIColor(red: 0.065, green: 0.065, blue: 0.075, alpha: 1.0)
                let wave = UIColor(red: 0.85, green: 0.87, blue: 0.92, alpha: 1.0)
                return ViewController.PlayerArtworkPalette(topColor: top, bottomColor: bottom, waveColor: wave)
            } else {
                let top: UIColor
                if isWarm {
                    top = UIColor(red: 0.14, green: 0.12, blue: 0.12, alpha: 1.0)
                } else if isCool {
                    top = UIColor(red: 0.11, green: 0.13, blue: 0.16, alpha: 1.0)
                } else {
                    top = UIColor(red: 0.13, green: 0.13, blue: 0.14, alpha: 1.0)
                }
                let bottom = UIColor(red: 0.045, green: 0.045, blue: 0.05, alpha: 1.0)
                let wave = UIColor(red: 0.72, green: 0.74, blue: 0.80, alpha: 1.0)
                return ViewController.PlayerArtworkPalette(topColor: top, bottomColor: bottom, waveColor: wave)
            }
        } else {
            if isLightArtwork {
                let top: UIColor
                if isWarm {
                    top = UIColor(red: 0.94, green: 0.92, blue: 0.90, alpha: 1.0)
                } else if isCool {
                    top = UIColor(red: 0.90, green: 0.92, blue: 0.96, alpha: 1.0)
                } else {
                    top = UIColor(red: 0.92, green: 0.92, blue: 0.94, alpha: 1.0)
                }
                let bottom = UIColor(red: 0.96, green: 0.96, blue: 0.98, alpha: 1.0)
                let wave = UIColor(red: 0.50, green: 0.54, blue: 0.62, alpha: 1.0)
                return ViewController.PlayerArtworkPalette(topColor: top, bottomColor: bottom, waveColor: wave)
            } else {
                let top = UIColor(red: 0.86, green: 0.87, blue: 0.90, alpha: 1.0)
                let bottom = UIColor(red: 0.94, green: 0.94, blue: 0.96, alpha: 1.0)
                let wave = UIColor(red: 0.42, green: 0.45, blue: 0.50, alpha: 1.0)
                return ViewController.PlayerArtworkPalette(topColor: top, bottomColor: bottom, waveColor: wave)
            }
        }
    }

    private func defaultMonochromePalette(isDark: Bool, avgLuminance: CGFloat) -> ViewController.PlayerArtworkPalette {
        makeMonochromePalette(isDark: isDark, avgLuminance: avgLuminance, avgR: 0.5, avgG: 0.5, avgB: 0.5)
    }
}
