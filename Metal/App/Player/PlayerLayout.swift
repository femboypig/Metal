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
    func setupPage2NowPlaying() {
        playerSlidingSurface.backgroundColor = .clear

        // Full Edge-to-Edge Dynamic Ambient Gradient Background (Fills status bar notch & home indicator)
        let gradient = CAGradientLayer()
        gradient.colors = [
            UIColor(red: 0.13, green: 0.13, blue: 0.15, alpha: 1.0).cgColor,
            UIColor(red: 0.035, green: 0.035, blue: 0.045, alpha: 1.0).cgColor
        ]
        gradient.locations = [0.0, 1.0]
        gradient.startPoint = CGPoint(x: 0.5, y: 0.0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1.0)
        playerSlidingSurface.layer.insertSublayer(gradient, at: 0)
        playerGradientLayer = gradient

        // --- 1. Top Navigation Bar (Positioned at Safe Area Top) ---
        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        playerSlidingSurface.addSubview(topBar)
        playerTransitionHeader = topBar

        let dismissButton = UIButton(type: .system)
        dismissButton.translatesAutoresizingMaskIntoConstraints = false
        dismissButton.setImage(UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)), for: .normal)
        dismissButton.tintColor = .white
        dismissButton.addTarget(self, action: #selector(dismissPlayerTapped), for: .touchUpInside)
        topBar.addSubview(dismissButton)
        playerDismissButton = dismissButton

        playerHeaderLabel = UILabel()
        playerHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        playerHeaderLabel.font = UIFont(name: "Georgia-Bold", size: 13)
        playerHeaderLabel.textColor = UIColor.white.withAlphaComponent(0.85)
        playerHeaderLabel.textAlignment = .center
        playerHeaderLabel.numberOfLines = 1
        playerHeaderLabel.lineBreakMode = .byTruncatingTail
        playerHeaderLabel.clipsToBounds = true
        playerHeaderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        playerHeaderLabel.text = "ALL SONGS"
        topBar.addSubview(playerHeaderLabel)

        let topOptionsButton = UIButton(type: .system)
        topOptionsButton.translatesAutoresizingMaskIntoConstraints = false
        topOptionsButton.setImage(UIImage(systemName: "ellipsis", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .bold)), for: .normal)
        topOptionsButton.tintColor = .white
        topOptionsButton.showsMenuAsPrimaryAction = true
        topOptionsButton.menu = makePlayerOptionsMenu()
        topOptionsButton.addTarget(self, action: #selector(optionsTapped), for: .touchUpInside)
        topBar.addSubview(topOptionsButton)
        playerOptionsButton = topOptionsButton

        // --- 2. Bottom Secondary Bar (Positioned at Safe Area Bottom) ---
        let bottomBar = UIStackView()
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.axis = .horizontal
        bottomBar.alignment = .center
        bottomBar.distribution = .equalSpacing
        playerSlidingSurface.addSubview(bottomBar)
        playerTransitionFooter = bottomBar

        let deviceButton = UIButton(type: .custom)
        deviceButton.translatesAutoresizingMaskIntoConstraints = false
        deviceButton.setImage(PlaybackIcon.broadcast.image(size: 22), for: .normal)
        deviceButton.tintColor = UIColor.white.withAlphaComponent(0.85)
        deviceButton.accessibilityLabel = "Audio Output"
        deviceButton.addTarget(self, action: #selector(deviceButtonTapped), for: .touchUpInside)

        let routePicker = AVRoutePickerView()
        routePicker.tag = 8801
        routePicker.translatesAutoresizingMaskIntoConstraints = false
        routePicker.prioritizesVideoDevices = false
        // Keep the native route picker interactive over the custom glyph.
        routePicker.tintColor = .clear
        routePicker.activeTintColor = .clear
        routePicker.backgroundColor = .clear
        deviceButton.addSubview(routePicker)

        bottomBar.addArrangedSubview(deviceButton)
        playerDeviceButton = deviceButton

        NSLayoutConstraint.activate([
            deviceButton.widthAnchor.constraint(equalToConstant: 36),
            deviceButton.heightAnchor.constraint(equalToConstant: 36),
            routePicker.topAnchor.constraint(equalTo: deviceButton.topAnchor),
            routePicker.bottomAnchor.constraint(equalTo: deviceButton.bottomAnchor),
            routePicker.leadingAnchor.constraint(equalTo: deviceButton.leadingAnchor),
            routePicker.trailingAnchor.constraint(equalTo: deviceButton.trailingAnchor)
        ])

        let rightBottomStack = UIStackView()
        rightBottomStack.axis = .horizontal
        rightBottomStack.spacing = 8
        rightBottomStack.alignment = .center
        bottomBar.addArrangedSubview(rightBottomStack)

        let shareButton = UIButton(type: .system)
        shareButton.setImage(PlaybackIcon.share.footerImage(), for: .normal)
        shareButton.tintColor = UIColor.white.withAlphaComponent(0.8)
        shareButton.addTarget(self, action: #selector(shareButtonTapped), for: .touchUpInside)
        rightBottomStack.addArrangedSubview(shareButton)
        playerShareButton = shareButton

        let queueButton = UIButton(type: .system)
        queueButton.setImage(PlaybackIcon.queue.footerImage(), for: .normal)
        queueButton.tintColor = UIColor.white.withAlphaComponent(0.8)
        queueButton.addTarget(self, action: #selector(queueButtonTapped), for: .touchUpInside)
        rightBottomStack.addArrangedSubview(queueButton)
        playerQueueButton = queueButton

        // Equal control frames keep the wide queue glyph centered beside share.
        for button in [shareButton, queueButton] {
            button.translatesAutoresizingMaskIntoConstraints = false
            button.contentHorizontalAlignment = .center
            button.contentVerticalAlignment = .center
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 36),
                button.heightAnchor.constraint(equalToConstant: 36)
            ])
        }

        // --- 3. Vertically Centered Main Body (Y-Center of Screen) ---
        let centerContentView = UIView()
        centerContentView.translatesAutoresizingMaskIntoConstraints = false
        centerContentView.clipsToBounds = false
        playerSlidingSurface.addSubview(centerContentView)

        // 0. Cover Art Carousel (Peek Left, Dominant Center, Peek Right)
        coverCarouselContainer = UIView()
        coverCarouselContainer.translatesAutoresizingMaskIntoConstraints = false
        coverCarouselContainer.clipsToBounds = false
        coverCarouselContainer.isUserInteractionEnabled = true
        centerContentView.addSubview(coverCarouselContainer)

        coverPan = UIPanGestureRecognizer(target: self, action: #selector(dragPlayerCovers(_:)))
        coverPan.delegate = self
        coverPan.maximumNumberOfTouches = 1
        coverCarouselContainer.addGestureRecognizer(coverPan)

        // Previous Cover (Left) - Dimmed
        leftCoverCard = UIView()
        leftCoverCard.translatesAutoresizingMaskIntoConstraints = false
        leftCoverCard.backgroundColor = .clear
        leftCoverCard.layer.cornerRadius = 18
        leftCoverCard.layer.cornerCurve = .continuous
        leftCoverCard.layer.borderWidth = 0.5
        leftCoverCard.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        leftCoverCard.layer.shadowColor = UIColor.black.cgColor
        leftCoverCard.layer.shadowOpacity = 0.25
        leftCoverCard.layer.shadowRadius = 12
        leftCoverCard.layer.shadowOffset = CGSize(width: 0, height: 6)
        leftCoverCard.clipsToBounds = false
        leftCoverCard.layer.zPosition = 1
        leftCoverCard.isUserInteractionEnabled = true
        leftCoverCard.alpha = 1
        coverCarouselContainer.addSubview(leftCoverCard)

        leftCoverImageView = GlassArtworkImageView()
        leftCoverImageView.translatesAutoresizingMaskIntoConstraints = false
        leftCoverImageView.contentMode = .scaleAspectFill
        leftCoverImageView.layer.cornerRadius = 18
        leftCoverImageView.layer.cornerCurve = .continuous
        leftCoverImageView.clipsToBounds = true
        leftCoverCard.addSubview(leftCoverImageView)

        leftCoverDimOverlay = UIView()
        leftCoverDimOverlay.translatesAutoresizingMaskIntoConstraints = false
        leftCoverDimOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.20)
        leftCoverDimOverlay.layer.cornerRadius = 18
        leftCoverDimOverlay.layer.cornerCurve = .continuous
        leftCoverDimOverlay.clipsToBounds = true
        leftCoverDimOverlay.isUserInteractionEnabled = false
        leftCoverCard.addSubview(leftCoverDimOverlay)

        let leftTap = UITapGestureRecognizer(target: self, action: #selector(leftCoverTapped))
        leftCoverCard.addGestureRecognizer(leftTap)

        // Next Cover (Right) - Dimmed
        rightCoverCard = UIView()
        rightCoverCard.translatesAutoresizingMaskIntoConstraints = false
        rightCoverCard.backgroundColor = .clear
        rightCoverCard.layer.cornerRadius = 18
        rightCoverCard.layer.cornerCurve = .continuous
        rightCoverCard.layer.borderWidth = 0.5
        rightCoverCard.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        rightCoverCard.layer.shadowColor = UIColor.black.cgColor
        rightCoverCard.layer.shadowOpacity = 0.25
        rightCoverCard.layer.shadowRadius = 12
        rightCoverCard.layer.shadowOffset = CGSize(width: 0, height: 6)
        rightCoverCard.clipsToBounds = false
        rightCoverCard.layer.zPosition = 1
        rightCoverCard.isUserInteractionEnabled = true
        rightCoverCard.alpha = 1
        coverCarouselContainer.addSubview(rightCoverCard)

        rightCoverImageView = GlassArtworkImageView()
        rightCoverImageView.translatesAutoresizingMaskIntoConstraints = false
        rightCoverImageView.contentMode = .scaleAspectFill
        rightCoverImageView.layer.cornerRadius = 18
        rightCoverImageView.layer.cornerCurve = .continuous
        rightCoverImageView.clipsToBounds = true
        rightCoverCard.addSubview(rightCoverImageView)

        rightCoverDimOverlay = UIView()
        rightCoverDimOverlay.translatesAutoresizingMaskIntoConstraints = false
        rightCoverDimOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.20)
        rightCoverDimOverlay.layer.cornerRadius = 18
        rightCoverDimOverlay.layer.cornerCurve = .continuous
        rightCoverDimOverlay.clipsToBounds = true
        rightCoverDimOverlay.isUserInteractionEnabled = false
        rightCoverCard.addSubview(rightCoverDimOverlay)

        let rightTap = UITapGestureRecognizer(target: self, action: #selector(rightCoverTapped))
        rightCoverCard.addGestureRecognizer(rightTap)

        // The wrapper moves the current artwork independently of the carousel's track transforms.
        playerArtworkMotionView = UIView()
        playerArtworkMotionView.translatesAutoresizingMaskIntoConstraints = false
        playerArtworkMotionView.layer.zPosition = 2
        coverCarouselContainer.addSubview(playerArtworkMotionView)
        NSLayoutConstraint.activate([
            playerArtworkMotionView.topAnchor.constraint(equalTo: coverCarouselContainer.topAnchor),
            playerArtworkMotionView.bottomAnchor.constraint(equalTo: coverCarouselContainer.bottomAnchor),
            playerArtworkMotionView.leadingAnchor.constraint(equalTo: coverCarouselContainer.leadingAnchor),
            playerArtworkMotionView.trailingAnchor.constraint(equalTo: coverCarouselContainer.trailingAnchor)
        ])

        // Center Cover (Current Track)
        coverArtCard = UIView()
        coverArtCard.translatesAutoresizingMaskIntoConstraints = false
        coverArtCard.backgroundColor = .clear
        coverArtCard.layer.cornerRadius = 18
        coverArtCard.layer.cornerCurve = .continuous
        coverArtCard.layer.borderWidth = 0.5
        coverArtCard.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        coverArtCard.layer.shadowColor = UIColor.black.cgColor
        coverArtCard.layer.shadowOpacity = 0.35
        coverArtCard.layer.shadowRadius = 16
        coverArtCard.layer.shadowOffset = CGSize(width: 0, height: 8)
        coverArtCard.clipsToBounds = false
        coverArtCard.layer.zPosition = 2
        coverArtCard.isUserInteractionEnabled = true
        playerArtworkMotionView.addSubview(coverArtCard)

        coverImageView = GlassArtworkImageView()
        coverImageView.translatesAutoresizingMaskIntoConstraints = false
        coverImageView.contentMode = .scaleAspectFill
        coverImageView.layer.cornerRadius = 18
        coverImageView.layer.cornerCurve = .continuous
        coverImageView.clipsToBounds = true
        coverArtCard.addSubview(coverImageView)

        coverDimOverlay = UIView()
        coverDimOverlay.translatesAutoresizingMaskIntoConstraints = false
        coverDimOverlay.backgroundColor = UIColor.black.withAlphaComponent(0.20)
        coverDimOverlay.layer.cornerRadius = 18
        coverDimOverlay.layer.cornerCurve = .continuous
        coverDimOverlay.clipsToBounds = true
        coverDimOverlay.isUserInteractionEnabled = false
        coverDimOverlay.alpha = 0.0
        coverArtCard.addSubview(coverDimOverlay)

        let centerTap = UITapGestureRecognizer(target: self, action: #selector(centerCoverTapped))
        coverArtCard.addGestureRecognizer(centerTap)

        // Info Stack (Title + Artist on left, Heart Favorite button on right)
        let infoStack = UIStackView()
        infoStack.translatesAutoresizingMaskIntoConstraints = false
        infoStack.axis = .horizontal
        infoStack.alignment = .center
        infoStack.spacing = 12
        centerContentView.addSubview(infoStack)

        let textStack = UIStackView()
        textStack.axis = .vertical
        textStack.spacing = 4
        infoStack.addArrangedSubview(textStack)

        trackTitleLabel = UILabel()
        trackTitleLabel.font = UIFont(name: "Georgia-Bold", size: 22)
        trackTitleLabel.textColor = .white
        trackTitleLabel.textAlignment = .left
        trackTitleLabel.numberOfLines = 2
        trackTitleLabel.text = "No Track Selected"
        textStack.addArrangedSubview(trackTitleLabel)

        artistLabel = UILabel()
        artistLabel.font = UIFont(name: "Georgia-Italic", size: 16)
        artistLabel.textColor = UIColor.white.withAlphaComponent(0.65)
        artistLabel.textAlignment = .left
        artistLabel.text = "Select a song"
        textStack.addArrangedSubview(artistLabel)

        playerFavoriteButton = UIButton(type: .custom)
        playerFavoriteButton.backgroundColor = .clear
        playerFavoriteButton.translatesAutoresizingMaskIntoConstraints = false
        playerFavoriteButton.setImage(PlaybackIcon.heartOutline.image(size: 24), for: .normal)
        playerFavoriteButton.tintColor = UIColor.white.withAlphaComponent(0.8)
        playerFavoriteButton.setContentHuggingPriority(.required, for: .horizontal)
        playerFavoriteButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        playerFavoriteButton.addTarget(self, action: #selector(playerFavoriteTapped), for: .touchUpInside)
        infoStack.addArrangedSubview(playerFavoriteButton)

        // Progress Slider & Timers
        progressSlider = UISlider()
        progressSlider.translatesAutoresizingMaskIntoConstraints = false
        progressSlider.minimumTrackTintColor = .white
        progressSlider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.25)
        progressSlider.setThumbImage(makeThumbImage(size: 10), for: .normal)
        progressSlider.addTarget(self, action: #selector(sliderValueChanging(_:)), for: .valueChanged)
        progressSlider.addTarget(self, action: #selector(sliderFinishedChanging(_:)), for: [.touchUpInside, .touchUpOutside])
        centerContentView.addSubview(progressSlider)

        elapsedLabel = UILabel()
        elapsedLabel.translatesAutoresizingMaskIntoConstraints = false
        elapsedLabel.font = UIFont(name: "Georgia-Italic", size: 12)
        elapsedLabel.textColor = UIColor.white.withAlphaComponent(0.65)
        elapsedLabel.text = "0:00"
        centerContentView.addSubview(elapsedLabel)

        remainingLabel = UILabel()
        remainingLabel.translatesAutoresizingMaskIntoConstraints = false
        remainingLabel.font = UIFont(name: "Georgia-Italic", size: 12)
        remainingLabel.textColor = UIColor.white.withAlphaComponent(0.65)
        remainingLabel.text = "-0:00"
        centerContentView.addSubview(remainingLabel)

        // Main Controls Stack (5 buttons)
        let controlsStack = UIStackView()
        controlsStack.translatesAutoresizingMaskIntoConstraints = false
        controlsStack.axis = .horizontal
        controlsStack.alignment = .center
        controlsStack.distribution = .equalSpacing
        centerContentView.addSubview(controlsStack)
        playerMainControls = controlsStack

        shuffleButton = UIButton(type: .system)
        shuffleButton.setImage(PlaybackIcon.shuffle.image(size: 20), for: .normal)
        shuffleButton.tintColor = UIColor.white.withAlphaComponent(0.4)
        shuffleButton.addTarget(self, action: #selector(shuffleTapped), for: .touchUpInside)
        controlsStack.addArrangedSubview(shuffleButton)

        let prevButton = UIButton(type: .system)
        prevButton.setImage(PlaybackIcon.previous.image(size: 26), for: .normal)
        prevButton.tintColor = .white
        prevButton.addTarget(self, action: #selector(playPreviousTrack), for: .touchUpInside)
        controlsStack.addArrangedSubview(prevButton)
        playerPrevButton = prevButton

        playPauseButton = UIButton(type: .custom)
        playPauseButton.translatesAutoresizingMaskIntoConstraints = false
        playPauseButton.backgroundColor = .white
        playPauseButton.layer.cornerRadius = 32
        playPauseButton.tintColor = .black
        playPauseButton.setImage(PlaybackIcon.play.image(size: 24), for: .normal)
        playPauseButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)
        controlsStack.addArrangedSubview(playPauseButton)

        let nextButton = UIButton(type: .system)
        nextButton.setImage(PlaybackIcon.next.image(size: 26), for: .normal)
        nextButton.tintColor = .white
        nextButton.addTarget(self, action: #selector(playNextTrack), for: .touchUpInside)
        controlsStack.addArrangedSubview(nextButton)
        playerNextButton = nextButton

        repeatButton = UIButton(type: .system)
        repeatButton.setImage(PlaybackIcon.repeatAll.image(size: 20), for: .normal)
        repeatButton.tintColor = UIColor.white.withAlphaComponent(0.4)
        repeatButton.addTarget(self, action: #selector(repeatTapped), for: .touchUpInside)
        controlsStack.addArrangedSubview(repeatButton)

        // Layout Constraints
        NSLayoutConstraint.activate([
            // Top Bar (SafeArea top)
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            topBar.leadingAnchor.constraint(equalTo: playerSlidingSurface.leadingAnchor, constant: 20),
            topBar.trailingAnchor.constraint(equalTo: playerSlidingSurface.trailingAnchor, constant: -20),
            topBar.heightAnchor.constraint(equalToConstant: 36),

            dismissButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            dismissButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            dismissButton.widthAnchor.constraint(equalToConstant: 44),
            dismissButton.heightAnchor.constraint(equalToConstant: 44),

            playerHeaderLabel.leadingAnchor.constraint(equalTo: dismissButton.trailingAnchor, constant: 12),
            playerHeaderLabel.trailingAnchor.constraint(equalTo: topOptionsButton.leadingAnchor, constant: -12),
            playerHeaderLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            topOptionsButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            topOptionsButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            topOptionsButton.widthAnchor.constraint(equalToConstant: 44),
            topOptionsButton.heightAnchor.constraint(equalToConstant: 44),

            // Bottom Bar (SafeArea bottom)
            bottomBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            bottomBar.leadingAnchor.constraint(equalTo: playerSlidingSurface.leadingAnchor, constant: 28),
            bottomBar.trailingAnchor.constraint(equalTo: playerSlidingSurface.trailingAnchor, constant: -28),
            bottomBar.heightAnchor.constraint(equalToConstant: 36),

            // Center Content View (Vertically centered on Y axis, edge-to-edge for carousel peek)
            centerContentView.centerYAnchor.constraint(equalTo: playerSlidingSurface.centerYAnchor, constant: -8),
            centerContentView.leadingAnchor.constraint(equalTo: playerSlidingSurface.leadingAnchor),
            centerContentView.trailingAnchor.constraint(equalTo: playerSlidingSurface.trailingAnchor),
            centerContentView.topAnchor.constraint(greaterThanOrEqualTo: topBar.bottomAnchor, constant: 12),
            centerContentView.bottomAnchor.constraint(lessThanOrEqualTo: bottomBar.topAnchor, constant: -12),

            // Cover Art Carousel Container
            coverCarouselContainer.topAnchor.constraint(equalTo: centerContentView.topAnchor),
            coverCarouselContainer.leadingAnchor.constraint(equalTo: centerContentView.leadingAnchor),
            coverCarouselContainer.trailingAnchor.constraint(equalTo: centerContentView.trailingAnchor),
            coverCarouselContainer.heightAnchor.constraint(equalToConstant: 336),

            // Center Card (Base size 264x264, centered in container)
            coverArtCard.widthAnchor.constraint(equalToConstant: 264),
            coverArtCard.heightAnchor.constraint(equalToConstant: 264),
            coverArtCard.centerXAnchor.constraint(equalTo: playerArtworkMotionView.centerXAnchor),
            coverArtCard.centerYAnchor.constraint(equalTo: playerArtworkMotionView.centerYAnchor),

            coverImageView.topAnchor.constraint(equalTo: coverArtCard.topAnchor),
            coverImageView.leadingAnchor.constraint(equalTo: coverArtCard.leadingAnchor),
            coverImageView.trailingAnchor.constraint(equalTo: coverArtCard.trailingAnchor),
            coverImageView.bottomAnchor.constraint(equalTo: coverArtCard.bottomAnchor),

            coverDimOverlay.topAnchor.constraint(equalTo: coverArtCard.topAnchor),
            coverDimOverlay.leadingAnchor.constraint(equalTo: coverArtCard.leadingAnchor),
            coverDimOverlay.trailingAnchor.constraint(equalTo: coverArtCard.trailingAnchor),
            coverDimOverlay.bottomAnchor.constraint(equalTo: coverArtCard.bottomAnchor),

            // Left Card (Base size 264x264, centered in container, translated via transform)
            leftCoverCard.widthAnchor.constraint(equalToConstant: 264),
            leftCoverCard.heightAnchor.constraint(equalToConstant: 264),
            leftCoverCard.centerXAnchor.constraint(equalTo: coverCarouselContainer.centerXAnchor),
            leftCoverCard.centerYAnchor.constraint(equalTo: coverCarouselContainer.centerYAnchor),

            leftCoverImageView.topAnchor.constraint(equalTo: leftCoverCard.topAnchor),
            leftCoverImageView.leadingAnchor.constraint(equalTo: leftCoverCard.leadingAnchor),
            leftCoverImageView.trailingAnchor.constraint(equalTo: leftCoverCard.trailingAnchor),
            leftCoverImageView.bottomAnchor.constraint(equalTo: leftCoverCard.bottomAnchor),

            leftCoverDimOverlay.topAnchor.constraint(equalTo: leftCoverCard.topAnchor),
            leftCoverDimOverlay.leadingAnchor.constraint(equalTo: leftCoverCard.leadingAnchor),
            leftCoverDimOverlay.trailingAnchor.constraint(equalTo: leftCoverCard.trailingAnchor),
            leftCoverDimOverlay.bottomAnchor.constraint(equalTo: leftCoverCard.bottomAnchor),

            // Right Card (Base size 264x264, centered in container, translated via transform)
            rightCoverCard.widthAnchor.constraint(equalToConstant: 264),
            rightCoverCard.heightAnchor.constraint(equalToConstant: 264),
            rightCoverCard.centerXAnchor.constraint(equalTo: coverCarouselContainer.centerXAnchor),
            rightCoverCard.centerYAnchor.constraint(equalTo: coverCarouselContainer.centerYAnchor),

            rightCoverImageView.topAnchor.constraint(equalTo: rightCoverCard.topAnchor),
            rightCoverImageView.leadingAnchor.constraint(equalTo: rightCoverCard.leadingAnchor),
            rightCoverImageView.trailingAnchor.constraint(equalTo: rightCoverCard.trailingAnchor),
            rightCoverImageView.bottomAnchor.constraint(equalTo: rightCoverCard.bottomAnchor),

            rightCoverDimOverlay.topAnchor.constraint(equalTo: rightCoverCard.topAnchor),
            rightCoverDimOverlay.leadingAnchor.constraint(equalTo: rightCoverCard.leadingAnchor),
            rightCoverDimOverlay.trailingAnchor.constraint(equalTo: rightCoverCard.trailingAnchor),
            rightCoverDimOverlay.bottomAnchor.constraint(equalTo: rightCoverCard.bottomAnchor),

            // Info Stack (below coverCarouselContainer)
            infoStack.topAnchor.constraint(equalTo: coverCarouselContainer.bottomAnchor, constant: 18),
            infoStack.leadingAnchor.constraint(equalTo: centerContentView.leadingAnchor, constant: 28),
            infoStack.trailingAnchor.constraint(equalTo: centerContentView.trailingAnchor, constant: -28),

            // Progress Slider & Labels
            progressSlider.topAnchor.constraint(equalTo: infoStack.bottomAnchor, constant: 18),
            progressSlider.leadingAnchor.constraint(equalTo: centerContentView.leadingAnchor, constant: 28),
            progressSlider.trailingAnchor.constraint(equalTo: centerContentView.trailingAnchor, constant: -28),

            elapsedLabel.topAnchor.constraint(equalTo: progressSlider.bottomAnchor, constant: 6),
            elapsedLabel.leadingAnchor.constraint(equalTo: progressSlider.leadingAnchor),

            remainingLabel.topAnchor.constraint(equalTo: progressSlider.bottomAnchor, constant: 6),
            remainingLabel.trailingAnchor.constraint(equalTo: progressSlider.trailingAnchor),

            // Main Controls Stack
            controlsStack.topAnchor.constraint(equalTo: elapsedLabel.bottomAnchor, constant: 18),
            controlsStack.leadingAnchor.constraint(equalTo: centerContentView.leadingAnchor, constant: 28),
            controlsStack.trailingAnchor.constraint(equalTo: centerContentView.trailingAnchor, constant: -28),
            controlsStack.bottomAnchor.constraint(equalTo: centerContentView.bottomAnchor),

            playPauseButton.widthAnchor.constraint(equalToConstant: 64),
            playPauseButton.heightAnchor.constraint(equalToConstant: 64)
        ])

        updateCarouselArtworks(animated: false)
        updatePlayerFonts()
        updatePlayerControlsTheme(isDark: traitCollection.userInterfaceStyle == .dark)
    }

    func makeThumbImage(size: CGFloat) -> UIImage? {
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        UIGraphicsBeginImageContextWithOptions(rect.size, false, 0)
        let context = UIGraphicsGetCurrentContext()
        let isDark = traitCollection.userInterfaceStyle == .dark
        let thumbColor = isDark ? UIColor.white : UIColor(red: 0.12, green: 0.12, blue: 0.15, alpha: 1.0)
        context?.setFillColor(thumbColor.cgColor)
        context?.fillEllipse(in: rect)
        let image = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        return image
    }

    func updatePlayerFonts() {
        let wideHeaderFont = UIFont(name: "DrukWide-Bold", size: 10) ?? UIFont.systemFont(ofSize: 11, weight: .heavy)
        let wideTitleFont = UIFont(name: "DrukWide-Bold", size: 16) ?? UIFont.systemFont(ofSize: 17, weight: .heavy)
        let wideArtistFont = UIFont(name: "DrukWide-Bold", size: 12) ?? UIFont.systemFont(ofSize: 13, weight: .bold)
        let wideTimerFont = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)

        playerHeaderLabel?.font = wideHeaderFont
        trackTitleLabel?.font = wideTitleFont
        artistLabel?.font = wideArtistFont
        elapsedLabel?.font = wideTimerFont
        remainingLabel?.font = wideTimerFont
    }

    func updatePlayerControlsTheme(isDark: Bool) {
        let primaryText = isDark ? UIColor.white : UIColor(red: 0.10, green: 0.10, blue: 0.12, alpha: 1.0)
        let secondaryText = isDark ? UIColor.white.withAlphaComponent(0.65) : UIColor(red: 0.38, green: 0.38, blue: 0.44, alpha: 1.0)
        let headerText = isDark ? UIColor.white.withAlphaComponent(0.85) : UIColor(red: 0.30, green: 0.30, blue: 0.35, alpha: 1.0)
        let iconTint = isDark ? UIColor.white.withAlphaComponent(0.85) : UIColor(red: 0.15, green: 0.15, blue: 0.18, alpha: 1.0)
        let subtleIconTint = isDark ? UIColor.white.withAlphaComponent(0.8) : UIColor(red: 0.35, green: 0.35, blue: 0.40, alpha: 1.0)
        let inactiveControl = isDark ? UIColor.white.withAlphaComponent(0.4) : UIColor(red: 0.55, green: 0.55, blue: 0.60, alpha: 0.6)
        let accentColor = UIColor(red: 0.85, green: 0.36, blue: 0.22, alpha: 1.0)

        playerDismissButton?.tintColor = iconTint
        playerOptionsButton?.tintColor = iconTint
        playerHeaderLabel?.textColor = headerText
        trackTitleLabel?.textColor = primaryText
        artistLabel?.textColor = secondaryText
        updatePlayerFavoriteButton()

        progressSlider?.minimumTrackTintColor = isDark ? .white : UIColor(red: 0.12, green: 0.12, blue: 0.15, alpha: 1.0)
        progressSlider?.maximumTrackTintColor = isDark ? UIColor.white.withAlphaComponent(0.25) : UIColor(red: 0.70, green: 0.70, blue: 0.75, alpha: 0.5)
        progressSlider?.setThumbImage(makeThumbImage(size: 10), for: .normal)

        elapsedLabel?.textColor = secondaryText
        remainingLabel?.textColor = secondaryText

        shuffleButton?.tintColor = playback.shuffle ? accentColor : inactiveControl
        repeatButton?.tintColor = playback.repeats ? accentColor : inactiveControl

        playerPrevButton?.tintColor = primaryText
        playPauseButton?.backgroundColor = isDark ? .white : UIColor(red: 0.12, green: 0.12, blue: 0.15, alpha: 1.0)
        playPauseButton?.tintColor = isDark ? .black : .white
        playerNextButton?.tintColor = primaryText

        playerDeviceButton?.tintColor = subtleIconTint
        playerShareButton?.tintColor = subtleIconTint
        playerQueueButton?.tintColor = subtleIconTint

        let cardBorder = isDark ? UIColor.white.withAlphaComponent(0.12).cgColor : UIColor.black.withAlphaComponent(0.08).cgColor
        coverArtCard?.layer.borderColor = cardBorder
        leftCoverCard?.layer.borderColor = cardBorder
        rightCoverCard?.layer.borderColor = cardBorder
    }
}

extension ViewController: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let index = playback.index, index < filteredTracks.count else { return nil }
        let track = filteredTracks[index]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            return self?.makeTrackContextMenu(for: track, at: index, isPlayer: true)
        }
    }
}
