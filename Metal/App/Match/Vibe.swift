import Lyrics
import Core
import MatchUI
import Design
import Audio
import Match
import Player
import Library
import UIKit
import AVFoundation
import SwiftUI

extension ViewController {
    func setupPulseExperience(header: UIView) {
        pulseHero = UIStackView()
        pulseHero.translatesAutoresizingMaskIntoConstraints = false
        pulseHero.axis = .vertical
        pulseHero.alignment = .center
        pulseHero.spacing = 12
        pulseHero.alpha = 0
        pulseHero.isUserInteractionEnabled = false
        page1.insertSubview(pulseHero, belowSubview: bottomPanel)

        pulsePlayButton = UIButton(type: .custom)
        pulsePlayButton.tintColor = .white
        pulsePlayButton.addTarget(self, action: #selector(pulsePlayTapped), for: .touchUpInside)
        pulseHero.addArrangedSubview(pulsePlayButton)
        pulsePlayButton.heightAnchor.constraint(equalToConstant: 48).isActive = true

        pulsePlayButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        pulsePlayButton.imageView?.contentMode = .center

        pulseCustomizeButton = UIButton(type: .system)
        var config = UIButton.Configuration.filled()
        config.title = "Customize"
        config.image = UIImage(systemName: "slider.horizontal.3", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11))
        config.imagePadding = 6
        config.baseForegroundColor = .white
        config.baseBackgroundColor = UIColor.black.withAlphaComponent(0.58)
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 9, leading: 15, bottom: 9, trailing: 15)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var result = attributes
            result.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
            return result
        }
        pulseCustomizeButton.configuration = config
        pulseCustomizeButton.addTarget(self, action: #selector(showVibeCustomization), for: .touchUpInside)
        pulseCustomizeButton.accessibilityLabel = "Customize your vibe"
        pulseHero.addArrangedSubview(pulseCustomizeButton)
        pulseHero.setCustomSpacing(8, after: pulsePlayButton)

        pulseReadabilityView = PulseCaptionShadeView(frame: .zero)
        pulseReadabilityView.translatesAutoresizingMaskIntoConstraints = false
        pulseReadabilityView.alpha = 0
        page1.insertSubview(pulseReadabilityView, belowSubview: pulseHero)
        pulseHeroCenterConstraint = pulseHero.centerYAnchor.constraint(equalTo: page1.topAnchor)
        NSLayoutConstraint.activate([
            pulseHero.centerXAnchor.constraint(equalTo: page1.centerXAnchor),
            pulseHeroCenterConstraint,
            pulseHero.leadingAnchor.constraint(greaterThanOrEqualTo: page1.leadingAnchor, constant: 20),
            pulseHero.trailingAnchor.constraint(lessThanOrEqualTo: page1.trailingAnchor, constant: -20),
            pulseReadabilityView.centerXAnchor.constraint(equalTo: pulsePlayButton.centerXAnchor),
            pulseReadabilityView.centerYAnchor.constraint(equalTo: pulsePlayButton.centerYAnchor, constant: 8),
            pulseReadabilityView.widthAnchor.constraint(equalToConstant: 300),
            pulseReadabilityView.heightAnchor.constraint(equalToConstant: 140)
        ])
        libraryPan = UIPanGestureRecognizer(target: self, action: #selector(dragLibrary(_:)))
        libraryPan.delegate = self
        page1.addGestureRecognizer(libraryPan)
        myWaveView.observeTouches(in: page1)
        searchBar.searchTextField.accessibilityHint = "Drag vertically to expand or hide the library"
        searchBar.searchTextField.accessibilityCustomActions = [UIAccessibilityCustomAction(
            name: "Expand or hide library", target: self, selector: #selector(toggleLibraryAccessibility))]
        myWaveView.onAudioFrame = { [weak self] in self?.samplePulseAudio() }
        myWaveView.setVibe(match.mode)
        updatePulseCustomizeAccessibility()
        updatePulsePlayButton()
        libraryCollapse = UserDefaults.standard.bool(forKey: "Metal_LibraryCollapsed") ? 1 : 0
    }

    @objc private func showVibeCustomization() {
        let screen = Customize(character: match.mode, settings: match.settings,
            close: { [weak self] in self?.dismiss(animated: true) },
            change: { [weak self] vibe, settings in self?.customize(vibe, settings: settings) })
        let controller = UIHostingController(rootView: screen)
        controller.modalPresentationStyle = .pageSheet
        controller.sheetPresentationController?.detents = [.large()]
        controller.sheetPresentationController?.prefersGrabberVisible = true
        controller.sheetPresentationController?.preferredCornerRadius = 38
        present(controller, animated: true)
    }

    private func customize(_ vibe: Mode, settings: Settings) {
        let previous = match.settings
        guard previous != settings || match.mode != vibe else { return }
        match.activation = nil
        match.configure(settings)
        match.startCustomizedVibe = true
        selectPulseVibe(vibe)
        updatePulsePlayButton()
        if playback.source == .pulseVibe {
            playback.context = pulsePlaybackContext
            playerHeaderLabel?.text = playback.context
        }
        if previous.language != settings.language {
            let urls = library.tracks.map(\.url)
            refreshVibeLanguages(urls, retaining: Set(urls.map(\.lastPathComponent)))
        }
        startCustomizedVibe()
        lastWidgetSelection = nil
        widgetPublicationGeneration += 1
        scheduleWidgetRecommendationsPublish()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func startCustomizedVibe() {
        customizeQueueTask?.cancel()
        customizeQueueTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let self else { return }
            self.customizeQueueTask = nil
            guard self.match.startCustomizedVibe else { return }
            self.activatePulseVibe(fromCustomization: true)
        }
    }

    func applyNewVibeEvidence() {
        customizationEvidenceRevision += 1
        if match.startCustomizedVibe {
            if match.activation == nil && customizeQueueTask == nil { startCustomizedVibe() }
        } else {
            refreshCustomizedQueue()
        }
    }

    func refreshVibeLanguages(_ urls: [URL], retaining ids: Set<String>) {
        pulseLanguageTask?.cancel()
        pulseLyricEvidence = pulseLyricEvidence.filter { ids.contains($0.key) }
        pulseLanguageTask = nil
        guard let language = match.settings.language else { return }
        let queued = Set(playback.items.map(\.url))
        let priority = urls.filter { queued.contains($0) || library.favorites.contains($0.lastPathComponent) }
        let prioritySet = Set(priority)
        let ordered = priority + urls.filter { !prioritySet.contains($0) }
        pulseLanguageTask = Task(priority: .utility) { [weak self] in
            try? await LanguageIndex.shared.scan(ordered, matching: language) { [weak self] batch in
                guard !Task.isCancelled, let self, self.match.settings.language == language else { return }
                var addedMatch = false
                for (id, scanned) in batch {
                    let current = self.pulseLyricEvidence[id]
                    if current?.language != nil || (current?.containsLyrics == true && !scanned.containsLyrics) { continue }
                    self.pulseLyricEvidence[id] = scanned
                    addedMatch = addedMatch || (scanned.language == language && current?.language != language)
                }
                guard addedMatch else { return }
                self.match.lastExtension = nil
                self.applyNewVibeEvidence()
                self.lastWidgetSelection = nil
                self.scheduleWidgetRecommendationsPublish()
            }
            guard !Task.isCancelled, let self, self.match.settings.language == language else { return }
            self.pulseLanguageTask = nil
            if self.match.startCustomizedVibe, self.match.activation == nil, self.customizeQueueTask == nil {
                self.startCustomizedVibe()
            }
        }
    }

    func vibeLanguage(for id: String) -> TrackLanguage? {
        let evidence = pulseLyricEvidence[id]
        if let identified = evidence?.language { return identified }
        guard evidence?.containsLyrics != true else { return nil }
        return indexCatalog.summaries[id]?.suggestsWordlessAudio == true ? .wordless : nil
    }

    func updatePulseCustomizeAccessibility() {
        pulseCustomizeButton.accessibilityValue = [match.mode.title, match.settings.activity?.rawValue,
            match.settings.mood?.rawValue, match.settings.language?.rawValue].compactMap { $0 }.joined(separator: ", ")
    }

    @objc func pulsePlayTapped() {
        if pulseHeroState.resumesPlayback { playOrPause() }
        else { activatePulseVibe() }
        becomeFirstResponder()
    }

    var pulseHeroState: MatchUI.Status {
        let queue = currentQueue
        let restorableTrack = !match.startCustomizedVibe && (playback.index.map {
            queue.indices.contains($0) && queue[$0].url.lastPathComponent == persistedSettings.lastTrackFile
        } ?? false)
        return MatchUI.Status(hasPlayer: playback.audio != nil || restorableTrack, isVibe: playback.source == .pulseVibe,
            isPlaying: playback.audio?.isPlaying == true, hasTracks: !library.tracks.isEmpty)
    }

    func updatePulsePlayButton() {
        let state = pulseHeroState
        let artwork = PulseControlArtwork.image(
            nowPlaying: state.hasPlayer && !state.isVibe, playing: state.isPlaying, compact: pulseCompactHero)
        pulsePlayButton?.setImage(artwork, for: .normal)
        pulsePlayButton?.accessibilityLabel = state.accessibilityLabel
        pulsePlayButton?.accessibilityValue = state.hasPlayer && !state.isVibe ? state.title : nil
        pulsePlayButton?.isEnabled = state.isEnabled
    }

    var pulseDrawerGeometry: DrawerGeometry {
        DrawerGeometry(safeTop: Double(page1.safeAreaInsets.top),
            safeBottom: Double(page1.safeAreaInsets.bottom), containerHeight: Double(page1.bounds.height))
    }

    func updateLibraryPresentationForLayout() {
        guard libraryViewport != nil, libraryTopConstraint != nil, page1.bounds.height > 0,
              !isLayingOutLibrary else { return }
        isLayingOutLibrary = true
        defer { isLayingOutLibrary = false }
        // Resolve safe areas before capturing one coherent geometry for this pass.
        // The mini-player's child frame may still belong to the previous layout at launch.
        page1.layoutIfNeeded()
        let geometry = pulseDrawerGeometry
        guard geometry.miniPlayerTop > 0 else { return }
        if geometry.travel < 1 { libraryCollapse = 0 }
        let pinnedToMiniPlayer = libraryCollapse == 1 && geometry.travel > 0
        // At the collapsed endpoint, Auto Layout follows the mini-player directly even if
        // safe-area insets change later in the first layout. No cached frame can overlap it.
        if pinnedToMiniPlayer {
            libraryTopConstraint.isActive = false
            libraryCollapsedTopConstraint.isActive = true
        } else {
            libraryCollapsedTopConstraint.isActive = false
            libraryTopConstraint.isActive = true
        }
        libraryTopConstraint.constant = geometry.top(progress: Double(libraryCollapse)) - Double(page1.safeAreaInsets.top)
        let expandedSearchTop = CGFloat(geometry.expandedTop + DrawerGeometry.searchOverscan)
        libraryTableHeightConstraint.constant = max(1, CGFloat(geometry.miniPlayerTop) - 10 - expandedSearchTop - 32)
        let compact = geometry.travel < 200
        if pulseCompactHero != compact {
            pulseCompactHero = compact
            updatePulsePlayButton()
            page1.layoutIfNeeded()
        }
        let progress = min(1, max(0, libraryCollapse))
        let expandedWaveHeight = expandedSearchTop + 94
        let compactCenter = expandedWaveHeight * 0.5 - min(page1.bounds.width, expandedWaveHeight) * 0.07
        let playOffset = pulsePlayButton.frame.midY - pulseHero.bounds.midY
        let endStackCenter = (page1.safeAreaInsets.top + 92 + CGFloat(geometry.collapsedTop) + 10) * 0.5 - 8
        let endPulseCenter = endStackCenter + playOffset
        let center = compactCenter + (endPulseCenter - compactCenter) * progress
        pulseHeroCenterConstraint.constant = center - playOffset
        page1.layoutIfNeeded()

        let fade = min(1, max(0, (progress - 0.78) / 0.22))
        let contentAlpha = 1 - fade * fade * (3 - 2 * fade)
        tableView.alpha = contentAlpha
        floatingFiltersContainer.alpha = contentAlpha
        tableView.isUserInteractionEnabled = progress < 0.95
        floatingFiltersContainer.isUserInteractionEnabled = progress < 0.95
        tableView.accessibilityElementsHidden = progress > 0.8
        floatingFiltersContainer.accessibilityElementsHidden = progress > 0.8
        let reveal = min(1, max(0, (progress - 0.2) / 0.45))
        let heroAlpha = reveal * reveal * (3 - 2 * reveal)
        pulseHero.alpha = heroAlpha
        pulseReadabilityView.alpha = compact ? 0 : heroAlpha
        pulseHero.isUserInteractionEnabled = progress > 0.8
        pulseHero.accessibilityElementsHidden = progress < 0.8
        let waveHeight = max(1, myWaveView.bounds.height)
        myWaveView.setPresentation(Float(progress), centerY: Float(center / waveHeight),
            compactHeight: Float(expandedWaveHeight / waveHeight))
    }

    @objc func toggleLibraryAccessibility() -> Bool {
        setLibraryCollapsed(libraryCollapse < 0.5, animated: true)
        return true
    }

    func stopLibraryMotion() {
        libraryDisplayLink?.invalidate()
        libraryDisplayLink = nil
        libraryMotionTime = 0
    }

    func setLibraryCollapsed(_ collapsed: Bool, animated: Bool, initialVelocity: CGFloat = 0) {
        guard libraryViewport != nil else { return }
        if collapsed { searchBar.resignFirstResponder() }
        stopLibraryMotion()
        libraryMotionTarget = collapsed && pulseDrawerGeometry.travel > 1 ? 1 : 0
        UserDefaults.standard.set(libraryMotionTarget > 0.5, forKey: "Metal_LibraryCollapsed")
        guard animated, !UIAccessibility.isReduceMotionEnabled,
              abs(libraryMotionTarget - libraryCollapse) > 0.001 else {
            libraryCollapse = libraryMotionTarget
            updateLibraryPresentationForLayout()
            return
        }
        libraryMotionVelocity = min(3, max(-3, initialVelocity))
        let driver = LibraryMotionDriver(owner: self)
        let link = CADisplayLink(target: driver, selector: #selector(LibraryMotionDriver.tick(_:)))
        link.preferredFramesPerSecond = 60
        libraryDisplayLink = link
        link.add(to: .main, forMode: .common)
    }

    func tickLibraryMotion(_ link: CADisplayLink) {
        let dt = CGFloat(libraryMotionTime > 0 ? min(1.0 / 30, link.timestamp - libraryMotionTime) : 1.0 / 60)
        libraryMotionTime = link.timestamp
        // Critically damped; no overshoot, model/presentation-frame mismatch or
        // separate shader easing. Every visual follows this one progress value.
        let next = DrawerMotion.step(position: Double(libraryCollapse),
            velocity: Double(libraryMotionVelocity), target: Double(libraryMotionTarget), delta: Double(dt))
        libraryMotionVelocity = CGFloat(next.velocity)
        libraryCollapse = CGFloat(next.position)
        if next.finished { stopLibraryMotion() }
        updateLibraryPresentationForLayout()
    }

    @objc func dragLibrary(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            stopLibraryMotion()
            libraryPanStart = libraryCollapse
            searchBar.resignFirstResponder()
            becomeFirstResponder()
            tableView.isScrollEnabled = false
        case .changed:
            libraryCollapse = min(1, max(0, libraryPanStart + pan.translation(in: page1).y / CGFloat(max(1, pulseDrawerGeometry.travel))))
            updateLibraryPresentationForLayout()
        case .ended, .cancelled, .failed:
            tableView.isScrollEnabled = true
            let velocity = Double(pan.velocity(in: page1).y)
            let target = pan.state == .ended
                ? pulseDrawerGeometry.destination(progress: Double(libraryCollapse), velocity: velocity)
                : (libraryPanStart > 0.5 ? 1.0 : 0.0)
            setLibraryCollapsed(target > 0.5, animated: true,
                initialVelocity: pan.state == .ended ? CGFloat(velocity / max(1, pulseDrawerGeometry.travel)) : 0)
        default: break
        }
    }

    @objc func pulseDidBecomeActive() {
        updatePulseVisibility()
        updateIntelligenceActivity()
        prepareAudioVibes()
    }

    func updatePulseVisibility() {
        guard isViewLoaded, let wave = myWaveView else { return }
        let active = UIApplication.shared.applicationState == .active && view.window != nil
            && (playerPresentation < 0.999 || playerPresentationAnimator != nil)
        if wave.setRenderingActive(active), !active { pulseAudioSampler.suspend() }
    }

    private func pulsePlayers() -> [AVAudioPlayer] {
        if playback.transition.isTransitioning {
            return [playback.transition.primaryPlayer, playback.transition.secondaryPlayer]
                .compactMap { $0 }.filter { $0.isPlaying && $0.url != nil }
        }
        guard let player = playback.audio, player.isPlaying, player.url != nil else { return [] }
        return [player]
    }

    func samplePulseAudio() {
        guard UIApplication.shared.applicationState == .active else { return }
        let players = pulsePlayers()
        myWaveView.setPlaying(!players.isEmpty)
        guard !players.isEmpty, !pulseSamplePending else { return }
        let sources = players.compactMap { player -> PulseAudioSource? in
            guard let url = player.url else { return nil }
            let id = url.lastPathComponent
            let time = player.currentTime
            let analysis = indexCatalog.details[id] ?? indexCatalog.summaries[id]
            let hint = Float(audioVibeCache[id]?.profile.bpm ?? 0)
            let cue = PulseCue(survey: analysis?.survey, at: time, tempoHint: hint)
            return PulseAudioSource(url: url, time: time, weight: players.count == 2 ? player.volume * player.volume : 1,
                                    bpm: cue.bpm, beatPhase: cue.phase, beatConfidence: cue.confidence,
                                    vocal: cue.vocal, structure: cue.structure)
        }
        guard sources.count == players.count else { return }
        let ids = Set(sources.map { $0.url.lastPathComponent })
        for id in ids.subtracting(pulseDetailIDs) where indexCatalog.details[id] == nil && indexCatalog.summaries[id] != nil {
            loadIntelligenceDetails(id)
        }
        pulseDetailIDs = ids.filter { indexCatalog.summaries[$0] != nil }

        let colors = sources.compactMap { source -> (PulsePalette, Float)? in
            if let cached = pulseArtworkColors[source.url] { return (cached, source.weight) }
            return library.tracks.first { $0.url == source.url }.map { (pulsePalette(for: $0), source.weight) }
        }
        if let first = colors.first {
            let last = colors.count == 2 ? colors.last : nil
            let fraction = (last?.1 ?? 0) / max(0.0001, first.1 + (last?.1 ?? 0))
            myWaveView.setPalette(last.map { first.0.mix(with: $0.0, fraction: fraction) } ?? first.0)
        }
        pulseSamplePending = true
        let requested = CACurrentMediaTime()
        pulseAudioSampler.sample(sources) { [weak self] frame in
            guard let self else { return }
            self.pulseSamplePending = false
            guard self.myWaveView?.renderingActive == true else { return }
            let active = self.pulsePlayers()
            let elapsed = CACurrentMediaTime() - requested
            guard elapsed < 0.32, active.count == players.count,
                  zip(active, players).allSatisfy({ $0.0 === $0.1 }),
                  zip(active, sources).allSatisfy({
                      abs($0.0.currentTime - $0.1.time - elapsed * Double($0.0.rate)) < 0.11
                  }) else { return }
            self.myWaveView.setAudioFrame(frame, delay: Float(elapsed))
        }
    }
}

extension ViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === coverPan {
            let velocity = coverPan.velocity(in: page2)
            return !lyricsVisible && playerPresentation > 0.99 && playerPresentationAnimator == nil && !isCarouselAnimating && currentQueue.count > 1
                && abs(velocity.x) > abs(velocity.y) * 1.15
        }
        if gestureRecognizer === playerDismissPan {
            if lyricsVisible, lyricsView.frame.contains(gestureRecognizer.location(in: lyricsView.superview)) { return false }
            guard playerPresentationTarget == 1, playerPresentation > 0.99,
                  playerPresentationAnimator == nil, !isCarouselAnimating, !isCoverDragging else { return false }
            let velocity = playerDismissPan.velocity(in: page2)
            var touched = page2.hitTest(playerDismissPan.location(in: page2), with: nil)
            while let candidate = touched, candidate !== page2 {
                if candidate is UIControl { return false }
                touched = candidate.superview
            }
            return velocity.y > 0 && abs(velocity.y) > abs(velocity.x) * 1.35
                && activeSheetView == nil && presentedViewController == nil
        }
        guard gestureRecognizer === libraryPan else { return true }
        guard pulseDrawerGeometry.travel > 1 else { return false }
        let velocity = libraryPan.velocity(in: page1)
        guard abs(velocity.y) > abs(velocity.x) * 1.15 else { return false }
        let point = libraryPan.location(in: page1)
        guard point.y < miniPlayerView.frame.minY - 10 else { return false }
        let searchFrame = searchBar.convert(searchBar.bounds, to: page1).insetBy(dx: 0, dy: -10)
        if searchFrame.contains(point) { return true }
        guard libraryViewport.frame.contains(point) else { return false }
        return libraryCollapse > 0.01 || (velocity.y > 0 && tableView.contentOffset.y <= -tableView.adjustedContentInset.top + 1)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        (gestureRecognizer === libraryPan && otherGestureRecognizer === tableView.panGestureRecognizer)
            || (otherGestureRecognizer === libraryPan && gestureRecognizer === tableView.panGestureRecognizer)
    }
}

private final class LibraryMotionDriver: NSObject {
    weak var owner: ViewController?
    init(owner: ViewController) { self.owner = owner }
    @objc func tick(_ link: CADisplayLink) {
        guard let owner else { link.invalidate(); return }
        owner.tickLibraryMotion(link)
    }
}

private final class PulseCaptionShadeView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        let gradient = layer as! CAGradientLayer
        gradient.type = .radial
        gradient.colors = [UIColor.black.withAlphaComponent(0.65).cgColor,
            UIColor.black.withAlphaComponent(0.28).cgColor, UIColor.clear.cgColor]
        gradient.locations = [0, 0.55, 1]
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 1)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

private enum PulseControlArtwork {
    private static let vibe = lettering("PulseYourVibe", canvas: CGSize(width: 656, height: 111), inkCenter: 60.67)
    private static let nowPlaying = lettering("PulseNowPlaying", canvas: CGSize(width: 828, height: 134), inkCenter: 63.72)
    private static let play = glyph(.play, inkCenter: CGPoint(x: 97.56, y: 126.88))
    private static let pause = glyph(.pause, inkCenter: CGPoint(x: 128, y: 127.79))

    private static let playVibe = row(play, vibe)
    private static let pauseVibe = row(pause, vibe)
    private static let playNow = row(play, nowPlaying)
    private static let pauseNow = row(pause, nowPlaying)

    static func image(nowPlaying: Bool, playing: Bool, compact: Bool) -> UIImage? {
        if compact { return playing ? pause : play }
        if nowPlaying { return playing ? pauseNow : playNow }
        return playing ? pauseVibe : playVibe
    }

    private static func row(_ glyph: UIImage?, _ title: UIImage?) -> UIImage? {
        guard let glyph else { return title }
        guard let title else { return glyph }
        let titleX = glyph.size.width + 10
        let size = CGSize(width: titleX + title.size.width, height: 32)
        return UIGraphicsImageRenderer(size: size).image { _ in
            glyph.draw(at: .zero)
            title.draw(at: CGPoint(x: titleX, y: 0))
        }.withRenderingMode(.alwaysTemplate)
    }

    private static func lettering(_ name: String, canvas: CGSize, inkCenter: CGFloat) -> UIImage? {
        guard let source = UIImage(named: name) else { return nil }
        // Both SVGs share a 100-unit cap height. Use the center of the filled
        // area so the descenders in Now Playing do not lift the lettering.
        let scale: CGFloat = 0.21
        let width = canvas.width * scale
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: 32)).image { _ in
            source.draw(in: CGRect(x: 0, y: 16 - inkCenter * scale, width: width, height: canvas.height * scale))
        }.withRenderingMode(.alwaysTemplate)
    }

    private static func glyph(_ icon: PlaybackIcon, inkCenter: CGPoint) -> UIImage? {
        guard let source = icon.image(size: 24) else { return nil }
        return UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { _ in
            source.draw(in: CGRect(x: 16 - inkCenter.x * 24 / 256,
                y: 16 - inkCenter.y * 24 / 256, width: 24, height: 24))
        }.withRenderingMode(.alwaysTemplate)
    }
}

extension ViewController {
    func selectPulseVibe(_ vibe: Mode) {
        match.select(vibe)
        myWaveView.setVibe(vibe)
        updatePulseCustomizeAccessibility()
    }

    func openYourVibe(_ vibe: Mode, autoplay: Bool) {
        loadViewIfNeeded()
        view.layoutIfNeeded()
        selectPulseVibe(vibe)
        setPlayerPresented(false, animated: false)
        setLibraryCollapsed(true, animated: false)
        if autoplay {
            if library.tracks.isEmpty { showToast(message: "Import music to play Your Vibe", success: false) }
            else { activatePulseVibe() }
        }
    }

    func activatePulseVibe(preferredTrack: Track? = nil, fromCustomization: Bool = false, onStarted: (() -> Void)? = nil) {
        guard !library.tracks.isEmpty else { return }
        if !fromCustomization { match.startCustomizedVibe = false }
        let evidenceRevision = customizationEvidenceRevision
        updateIntelligenceActivity()
        let current = currentPlaybackTrack()
        let snapshot = playbackQueueSnapshot()
        let wasPulse = playback.source == .pulseVibe
        let oldUpcoming = current == nil ? snapshot.trackIDs
            : Array(snapshot.trackIDs.dropFirst((snapshot.currentIndex ?? -1) + 1))
        let recent = wasPulse ? match.recent : []
        let seedTrack = preferredTrack ?? current
        let reserved = library.tracks.count > 1 || preferredTrack != nil
            ? Set(seedTrack.map { [$0.url.lastPathComponent] } ?? []) : []
        let request = UUID()
        match.activation = request
        let work = pulseRankingWork(from: vibeCandidates(),
            previousTrackID: seedTrack?.url.lastPathComponent, recentTrackIDs: pulseRecentListeningIDs,
            reservedTrackIDs: reserved,
            previousUpcoming: oldUpcoming, seed: UInt64.random(in: .min ... .max))
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (context, ids) = work()
            DispatchQueue.main.async {
                guard let self, self.match.activation == request else { return }
                self.match.activation = nil
                guard self.match.mode == context.vibe, self.match.settings == context.customization else { return }
                let byID = Dictionary(self.library.tracks.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
                let first = preferredTrack.flatMap { track -> [Track]? in
                    let id = track.url.lastPathComponent
                    guard let playable = byID[id],
                          context.customization.language.map({ context.languages[id] == $0 }) ?? true else { return nil }
                    return [playable]
                } ?? []
                let selection = first + ids.compactMap { byID[$0] }
                guard !selection.isEmpty else {
                    if fromCustomization {
                        if self.customizationEvidenceRevision != evidenceRevision {
                            self.startCustomizedVibe()
                            return
                        }
                        if self.pulseLanguageTask != nil { return }
                        self.match.startCustomizedVibe = false
                    }
                    if let current, self.currentPlaybackTrack()?.url == current.url,
                       context.eligible(reserving: []).contains(where: { $0.id == current.url.lastPathComponent }) {
                        if fromCustomization { self.keepCurrentVibe(current) }
                        return
                    }
                    if !self.library.tracks.isEmpty {
                        let message = context.customization.language == nil
                            ? "No matching tracks for this vibe yet"
                            : "No confirmed language matches"
                        self.showToast(message: message, success: false,
                            in: fromCustomization ? self.presentedViewController?.viewIfLoaded : nil)
                    }
                    return
                }
                self.publishPulseRanking(context, selected: ids)
                self.installPulseQueue(selection, oldUpcoming: oldUpcoming, recent: recent, onStarted: onStarted)
            }
        }
    }

    private func installPulseQueue(_ selection: [Track], oldUpcoming: [String], recent: [String],
                                   onStarted: (() -> Void)?) {
        match.startCustomizedVibe = false
        match.continuation = nil
        if playback.transition.isTransitioning { playback.transition.cancel(keeping: playback.audio) }
        playback.observe()
        isUpdatingMixQueue = true
        defer { isUpdatingMixQueue = false }
        match.previousUpcoming = Array(oldUpcoming.prefix(24))
        playback.source = .pulseVibe
        match.recent = recent
        playback.items = selection
        match.sessionID = UUID().uuidString
        playback.index = 0
        playback.context = pulsePlaybackContext
        playback.shuffle = false
        playback.repeats = false
        playback.shuffleOrder = []
        playback.shufflePosition = 0
        match.lastExtension = nil
        playback.discardPreparation()
        playerHeaderLabel?.text = playback.context
        queueSheetTable?.reloadData()
        queueSheetCountLabel?.text = "\(playback.items.count) songs in queue"
        // A new character or shake starts a fresh station immediately. Explicit
        // customization is a selection, not negative feedback about the old song.
        history.pendingEnd = .selection
        persistedSettings.playbackPosition = 0
        playCurrentTrack(onStarted: onStarted)
    }

    func shakePulseVibeIfVisible() -> Bool {
        let libraryVisible = !isPlayerPageVisible
        let showingVibe = (libraryVisible && (libraryCollapse > 0.5 || playback.source == .pulseVibe))
            || (isPlayerPageVisible && playback.source == .pulseVibe)
        guard showingVibe else { return false }
        guard UIApplication.shared.applicationState == .active,
              presentedViewController == nil, activeSheetView == nil,
              !searchBar.searchTextField.isFirstResponder, !isCarouselAnimating,
              library.tracks.count > 1 else { return true }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastMixShakeTime > 1.6 else { return true }
        lastMixShakeTime = now
        activatePulseVibe { [weak self] in
            guard let self else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.myWaveView.shakeMix()
            UIAccessibility.post(notification: .announcement,
                argument: "Vibe refreshed. Playing a new selection.")
        }
        return true
    }
}
