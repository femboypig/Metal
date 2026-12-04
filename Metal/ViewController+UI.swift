import MatchUI
import Design
import Audio
import Match
import Player
import Library
//
//  ViewController+UI.swift
//  Metal
//

import UIKit
import AVKit
import Darwin
import Metal
import MetalKit

extension ViewController {

    // MARK: - Adaptive Metal Palette

    func primaryBackgroundColor() -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.055, green: 0.055, blue: 0.063, alpha: 1.0)
                : UIColor(red: 0.965, green: 0.965, blue: 0.975, alpha: 1.0)
        }
    }

    func cardBackgroundColor() -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.095, green: 0.095, blue: 0.108, alpha: 1.0)
                : .white
        }
    }

    func cardBorderColor() -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor.white.withAlphaComponent(0.09)
                : UIColor.black.withAlphaComponent(0.10)
        }
    }

    func primaryTextColor() -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.957, green: 0.945, blue: 0.914, alpha: 1.0)
                : UIColor(red: 0.08, green: 0.08, blue: 0.095, alpha: 1.0)
        }
    }

    func secondaryTextColor() -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.57, green: 0.57, blue: 0.59, alpha: 1.0)
                : UIColor(red: 0.38, green: 0.38, blue: 0.42, alpha: 1.0)
        }
    }


    func primaryButtonColor() -> UIColor {
        UIColor(red: 0.85, green: 0.36, blue: 0.22, alpha: 1.0)
    }

    func primaryButtonTextColor() -> UIColor {
        .white
    }


    func miniPlayerBackgroundColor() -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.105, green: 0.105, blue: 0.118, alpha: 0.98)
                : UIColor.white.withAlphaComponent(0.98)
        }
    }

    // MARK: - UI Layout Setup

    func setupUI() {
        view.backgroundColor = primaryBackgroundColor()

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

    func setupPage1Library() {
        page1.backgroundColor = primaryBackgroundColor()

        // 1. Pure Visual Ambient Wave ("мумия / волна как у яндекс музыки")
        // Positioned in the open space below header titles down to the midpoint of the search bar
        myWaveView = Wave()
        myWaveView.translatesAutoresizingMaskIntoConstraints = false
        myWaveView.backgroundColor = .clear
        myWaveView.isUserInteractionEnabled = false
        myWaveView.clipsToBounds = true
        page1.addSubview(myWaveView)

        libraryViewport = UIView()
        libraryViewport.translatesAutoresizingMaskIntoConstraints = false
        libraryViewport.clipsToBounds = true
        page1.addSubview(libraryViewport)

        // 2. Bottom Underlay Panel ("снизу подложка, обрывается сзади половины searchsongs и по бокам закругляется")
        bottomPanel = UIView()
        bottomPanel.translatesAutoresizingMaskIntoConstraints = false
        bottomPanel.backgroundColor = cardBackgroundColor()
        bottomPanel.layer.cornerRadius = 28
        bottomPanel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        bottomPanel.layer.borderWidth = 0
        bottomPanel.layer.borderColor = cardBorderColor().cgColor
        bottomPanel.clipsToBounds = true
        page1.insertSubview(bottomPanel, belowSubview: libraryViewport)

        // 3. TableView (Songs List) - positioned over bottomPanel
        tableView = CylinderTableView()
        tableView.onLayoutSubviews = { [weak self] in
            self?.applyCylinderEffect()
        }
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.keyboardDismissMode = .onDrag
        tableView.delegate = self
        tableView.dataSource = self
        tableView.prefetchDataSource = self
        tableView.register(TrackCell.self, forCellReuseIdentifier: TrackCell.identifier)
        tableView.contentInset = UIEdgeInsets(top: 56, left: 0, bottom: 0, right: 0)
        tableView.scrollIndicatorInsets = UIEdgeInsets(top: 56, left: 0, bottom: 0, right: 0)
        libraryViewport.addSubview(tableView)

        applyTableGradientMask()

        // 4. Unified Floating Pill Bar for Filters (All, Favorites, playlists) - Floats ABOVE the songs list
        floatingFiltersContainer = UIView()
        floatingFiltersContainer.translatesAutoresizingMaskIntoConstraints = false
        floatingFiltersContainer.layer.cornerRadius = 20
        floatingFiltersContainer.layer.borderWidth = 0.5
        floatingFiltersContainer.layer.borderColor = cardBorderColor().cgColor
        floatingFiltersContainer.layer.shadowColor = UIColor.black.cgColor
        floatingFiltersContainer.layer.shadowOpacity = 0.16
        floatingFiltersContainer.layer.shadowRadius = 8
        floatingFiltersContainer.layer.shadowOffset = CGSize(width: 0, height: 3)
        libraryViewport.addSubview(floatingFiltersContainer)

        let pillGlass: UIView
        if #available(iOS 26.0, *) {
            pillGlass = UIVisualEffectView(effect: UIGlassEffect())
        } else {
            pillGlass = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        }
        pillGlass.translatesAutoresizingMaskIntoConstraints = false
        pillGlass.layer.cornerRadius = 20
        pillGlass.clipsToBounds = true
        pillGlass.isUserInteractionEnabled = false
        floatingFiltersContainer.addSubview(pillGlass)

        filtersScrollView = UIScrollView()
        filtersScrollView.translatesAutoresizingMaskIntoConstraints = false
        filtersScrollView.showsHorizontalScrollIndicator = false
        filtersScrollView.bounces = true
        filtersScrollView.layer.cornerRadius = 20
        filtersScrollView.clipsToBounds = true
        floatingFiltersContainer.addSubview(filtersScrollView)

        filtersStackView = UIStackView()
        filtersStackView.translatesAutoresizingMaskIntoConstraints = false
        filtersStackView.axis = .horizontal
        filtersStackView.spacing = 6
        filtersStackView.alignment = .center
        filtersScrollView.addSubview(filtersStackView)

        // 5. Search Bar - Acts as physical connector/bridge between header wave and bottomPanel
        searchBar = UISearchBar()
        searchBar.translatesAutoresizingMaskIntoConstraints = false
        searchBar.searchBarStyle = .minimal
        searchBar.backgroundImage = UIImage()
        searchBar.backgroundColor = .clear
        searchBar.layer.borderWidth = 0
        searchBar.placeholder = "Search songs..."
        searchBar.delegate = self
        searchBar.searchTextField.backgroundColor = cardBackgroundColor()
        searchBar.searchTextField.textColor = primaryTextColor()
        searchBar.searchTextField.leftView?.tintColor = secondaryTextColor()
        searchBar.searchTextField.layer.cornerRadius = 15
        searchBar.searchTextField.clipsToBounds = true
        searchBar.searchTextField.layer.borderWidth = 0.5
        searchBar.searchTextField.layer.borderColor = cardBorderColor().cgColor
        searchBar.layer.shadowColor = UIColor.black.cgColor
        searchBar.layer.shadowOpacity = 0.10
        searchBar.layer.shadowRadius = 6
        searchBar.layer.shadowOffset = CGSize(width: 0, height: 2)
        searchBar.clipsToBounds = false
        libraryViewport.addSubview(searchBar)

        // 6. Header Titles and Action Button (Mathematically centered between safe zone and search bar)
        let headerArea = UIView()
        headerArea.translatesAutoresizingMaskIntoConstraints = false
        headerArea.isUserInteractionEnabled = false
        page1.addSubview(headerArea)

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont(name: "Georgia-Bold", size: 38)
        titleLabel.textColor = primaryTextColor()
        titleLabel.text = "Metal."
        page1.addSubview(titleLabel)

        importButton = UIButton(type: .system)
        importButton.translatesAutoresizingMaskIntoConstraints = false
        let importImage = PlaybackIcon.plus.image(size: 19)
        if #available(iOS 26.0, *) {
            var configuration = UIButton.Configuration.glass()
            configuration.image = importImage
            configuration.baseForegroundColor = primaryTextColor()
            importButton.configuration = configuration
        } else {
            importButton.setImage(importImage, for: .normal)
            importButton.tintColor = primaryTextColor()
            importButton.backgroundColor = .clear
        }
        importButton.accessibilityLabel = "Import Music"
        importButton.addTarget(self, action: #selector(importMusicButtonTapped), for: .touchUpInside)
        page1.addSubview(importButton)

        // Miniplayer (Page 1 Interface - Floating Pill Card)
        miniPlayerView = UIView()
        miniPlayerView.translatesAutoresizingMaskIntoConstraints = false
        miniPlayerView.layer.cornerRadius = 20
        miniPlayerView.layer.cornerCurve = .continuous
        miniPlayerView.isUserInteractionEnabled = true

        if #available(iOS 26.0, *) {
            miniPlayerView.backgroundColor = .clear
            miniPlayerView.layer.borderWidth = 0

            let glassView = UIVisualEffectView(effect: UIGlassEffect())
            glassView.translatesAutoresizingMaskIntoConstraints = false
            glassView.isUserInteractionEnabled = false
            glassView.clipsToBounds = true
            glassView.layer.cornerRadius = 20
            glassView.layer.cornerCurve = .continuous
            miniPlayerView.addSubview(glassView)

            NSLayoutConstraint.activate([
                glassView.topAnchor.constraint(equalTo: miniPlayerView.topAnchor),
                glassView.leadingAnchor.constraint(equalTo: miniPlayerView.leadingAnchor),
                glassView.trailingAnchor.constraint(equalTo: miniPlayerView.trailingAnchor),
                glassView.bottomAnchor.constraint(equalTo: miniPlayerView.bottomAnchor)
            ])
        } else {
            miniPlayerView.backgroundColor = miniPlayerBackgroundColor()
            miniPlayerView.layer.borderWidth = 1
            miniPlayerView.layer.borderColor = cardBorderColor().resolvedColor(with: traitCollection).cgColor
            miniPlayerView.layer.shadowColor = UIColor.black.cgColor
            miniPlayerView.layer.shadowOffset = CGSize(width: 0, height: 8)
            miniPlayerView.layer.shadowOpacity = 0.20
            miniPlayerView.layer.shadowRadius = 18
        }
        page1.addSubview(miniPlayerView)

        let miniTap = UITapGestureRecognizer(target: self, action: #selector(miniPlayerTapped(_:)))
        miniTap.cancelsTouchesInView = false
        miniPlayerView.addGestureRecognizer(miniTap)
        
        let miniMenuInteraction = UIContextMenuInteraction(delegate: self)
        miniPlayerView.addInteraction(miniMenuInteraction)

        miniCoverCard = UIView()
        miniCoverCard.translatesAutoresizingMaskIntoConstraints = false
        miniCoverCard.layer.cornerRadius = 11
        miniCoverCard.layer.cornerCurve = .continuous
        miniCoverCard.clipsToBounds = true
        miniCoverCard.layer.borderWidth = 0
        miniPlayerView.addSubview(miniCoverCard)

        miniCoverView = GlassArtworkImageView()
        miniCoverView.translatesAutoresizingMaskIntoConstraints = false
        miniCoverView.contentMode = .scaleAspectFill
        miniCoverView.clipsToBounds = true
        miniCoverCard.addSubview(miniCoverView)

        let miniTextStack = UIStackView()
        miniTextStack.translatesAutoresizingMaskIntoConstraints = false
        miniTextStack.axis = .vertical
        miniTextStack.spacing = 2
        miniTextStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        miniPlayerView.addSubview(miniTextStack)

        miniTitleLabel = UILabel()
        miniTitleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: UIFont(name: "Georgia-Bold", size: 15) ?? .systemFont(ofSize: 15, weight: .semibold), maximumPointSize: 19)
        miniTitleLabel.adjustsFontForContentSizeCategory = true
        miniTitleLabel.numberOfLines = 1
        miniTitleLabel.lineBreakMode = .byTruncatingTail
        miniTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        miniTitleLabel.textColor = primaryTextColor()
        miniTitleLabel.text = "No Track Selected"
        miniTextStack.addArrangedSubview(miniTitleLabel)

        miniArtistLabel = UILabel()
        miniArtistLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: UIFont(name: "Georgia", size: 12) ?? .systemFont(ofSize: 12), maximumPointSize: 15)
        miniArtistLabel.adjustsFontForContentSizeCategory = true
        miniArtistLabel.numberOfLines = 1
        miniArtistLabel.lineBreakMode = .byTruncatingTail
        miniArtistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        miniArtistLabel.textColor = secondaryTextColor()
        miniArtistLabel.text = "Select a song below"
        miniTextStack.addArrangedSubview(miniArtistLabel)

        let miniControls = UIStackView()
        miniControls.translatesAutoresizingMaskIntoConstraints = false
        miniControls.axis = .horizontal
        miniControls.spacing = 0
        miniControls.setContentCompressionResistancePriority(.required, for: .horizontal)
        miniControls.alignment = .center
        miniPlayerView.addSubview(miniControls)

        miniFavoriteButton = UIButton(type: .custom)
        miniFavoriteButton.backgroundColor = .clear
        miniFavoriteButton.translatesAutoresizingMaskIntoConstraints = false
        miniFavoriteButton.tintColor = primaryTextColor()
        miniFavoriteButton.setImage(PlaybackIcon.heartOutline.image(size: 22), for: .normal)
        miniFavoriteButton.accessibilityLabel = "Add to Favorites"
        miniFavoriteButton.addTarget(self, action: #selector(miniFavoriteTapped), for: .touchUpInside)
        miniControls.addArrangedSubview(miniFavoriteButton)

        miniPlayPauseButton = UIButton(type: .custom)
        miniPlayPauseButton.translatesAutoresizingMaskIntoConstraints = false
        miniPlayPauseButton.tintColor = primaryTextColor()
        miniPlayPauseButton.layer.cornerRadius = 0
        miniPlayPauseButton.layer.borderWidth = 0
        miniPlayPauseButton.backgroundColor = .clear
        miniPlayPauseButton.accessibilityLabel = "Play"
        miniPlayPauseButton.setImage(PlaybackIcon.play.image(size: 22), for: .normal)
        miniPlayPauseButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)
        miniControls.addArrangedSubview(miniPlayPauseButton)

        libraryTopConstraint = libraryViewport.topAnchor.constraint(equalTo: page1.safeAreaLayoutGuide.topAnchor, constant: 82)
        libraryCollapsedTopConstraint = libraryViewport.topAnchor.constraint(equalTo: miniPlayerView.topAnchor,
            constant: -CGFloat(LibraryDrawerGeometry.collapsedTopSpacing))
        libraryTableHeightConstraint = tableView.heightAnchor.constraint(equalToConstant: 400)
        NSLayoutConstraint.activate([
            libraryTopConstraint,
            libraryViewport.leadingAnchor.constraint(equalTo: page1.leadingAnchor),
            libraryViewport.trailingAnchor.constraint(equalTo: page1.trailingAnchor),
            libraryViewport.bottomAnchor.constraint(equalTo: miniPlayerView.topAnchor, constant: -10),
            headerArea.topAnchor.constraint(equalTo: page1.safeAreaLayoutGuide.topAnchor),
            headerArea.heightAnchor.constraint(equalToConstant: 92),
            headerArea.leadingAnchor.constraint(equalTo: page1.leadingAnchor),
            headerArea.trailingAnchor.constraint(equalTo: page1.trailingAnchor),

            // Header Titles: titleLabel "Metal." and importButton "+" vertically centered mathematically between safe zone and search bar
            titleLabel.centerYAnchor.constraint(equalTo: headerArea.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: page1.leadingAnchor, constant: 20),

            importButton.centerYAnchor.constraint(equalTo: headerArea.centerYAnchor),
            importButton.trailingAnchor.constraint(equalTo: page1.trailingAnchor, constant: -20),
            importButton.widthAnchor.constraint(equalToConstant: 40),
            importButton.heightAnchor.constraint(equalToConstant: 40),

            // Search Bar: sits with generous empty space below safe zone, bridging the wave and bottomPanel
            searchBar.topAnchor.constraint(equalTo: libraryViewport.topAnchor, constant: 10),
            searchBar.leadingAnchor.constraint(equalTo: page1.leadingAnchor, constant: 14),
            searchBar.trailingAnchor.constraint(equalTo: page1.trailingAnchor, constant: -14),
            searchBar.heightAnchor.constraint(equalToConstant: 44),

            // Pure Visual Wave: flows across the entire header area and spreads down behind bottomPanel's rounded corners
            myWaveView.topAnchor.constraint(equalTo: page1.topAnchor),
            myWaveView.leadingAnchor.constraint(equalTo: page1.leadingAnchor),
            myWaveView.trailingAnchor.constraint(equalTo: page1.trailingAnchor),
            myWaveView.bottomAnchor.constraint(equalTo: miniPlayerView.topAnchor, constant: -10),

            // Bottom Underlay Panel: starts at the center of searchBar and extends to bottom of screen
            bottomPanel.topAnchor.constraint(equalTo: searchBar.centerYAnchor),
            bottomPanel.leadingAnchor.constraint(equalTo: page1.leadingAnchor),
            bottomPanel.trailingAnchor.constraint(equalTo: page1.trailingAnchor),
            bottomPanel.bottomAnchor.constraint(equalTo: page1.bottomAnchor),

            // Floating Filters Container: floats above the song list inside the bottom panel, self-centering capsule
            floatingFiltersContainer.topAnchor.constraint(equalTo: bottomPanel.topAnchor, constant: 28),
            floatingFiltersContainer.centerXAnchor.constraint(equalTo: page1.centerXAnchor),
            floatingFiltersContainer.leadingAnchor.constraint(greaterThanOrEqualTo: page1.leadingAnchor, constant: 16),
            floatingFiltersContainer.trailingAnchor.constraint(lessThanOrEqualTo: page1.trailingAnchor, constant: -16),
            floatingFiltersContainer.heightAnchor.constraint(equalToConstant: 40),

            pillGlass.topAnchor.constraint(equalTo: floatingFiltersContainer.topAnchor),
            pillGlass.leadingAnchor.constraint(equalTo: floatingFiltersContainer.leadingAnchor),
            pillGlass.trailingAnchor.constraint(equalTo: floatingFiltersContainer.trailingAnchor),
            pillGlass.bottomAnchor.constraint(equalTo: floatingFiltersContainer.bottomAnchor),

            filtersScrollView.topAnchor.constraint(equalTo: floatingFiltersContainer.topAnchor),
            filtersScrollView.leadingAnchor.constraint(equalTo: floatingFiltersContainer.leadingAnchor, constant: 6),
            filtersScrollView.trailingAnchor.constraint(equalTo: floatingFiltersContainer.trailingAnchor, constant: -6),
            filtersScrollView.bottomAnchor.constraint(equalTo: floatingFiltersContainer.bottomAnchor),

            filtersStackView.topAnchor.constraint(equalTo: filtersScrollView.contentLayoutGuide.topAnchor),
            filtersStackView.bottomAnchor.constraint(equalTo: filtersScrollView.contentLayoutGuide.bottomAnchor),
            filtersStackView.leadingAnchor.constraint(equalTo: filtersScrollView.contentLayoutGuide.leadingAnchor),
            filtersStackView.trailingAnchor.constraint(equalTo: filtersScrollView.contentLayoutGuide.trailingAnchor),
            filtersStackView.heightAnchor.constraint(equalTo: filtersScrollView.heightAnchor),

            // TableView (Songs List): sits over bottomPanel, content begins below floating filters
            tableView.topAnchor.constraint(equalTo: bottomPanel.topAnchor, constant: 28),
            tableView.leadingAnchor.constraint(equalTo: page1.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: page1.trailingAnchor),
            libraryTableHeightConstraint,

            // Mini Player Constraints
            miniPlayerView.leadingAnchor.constraint(equalTo: page1.leadingAnchor, constant: 16),
            miniPlayerView.trailingAnchor.constraint(equalTo: page1.trailingAnchor, constant: -16),
            miniPlayerView.bottomAnchor.constraint(equalTo: page1.safeAreaLayoutGuide.bottomAnchor, constant: -CGFloat(LibraryDrawerGeometry.miniPlayerBottomSpacing)),
            miniPlayerView.heightAnchor.constraint(equalToConstant: CGFloat(LibraryDrawerGeometry.miniPlayerHeight)),

            miniCoverCard.leadingAnchor.constraint(equalTo: miniPlayerView.leadingAnchor, constant: 10),
            miniCoverCard.centerYAnchor.constraint(equalTo: miniPlayerView.centerYAnchor),
            miniCoverCard.widthAnchor.constraint(equalToConstant: 42),
            miniCoverCard.heightAnchor.constraint(equalToConstant: 42),

            miniCoverView.topAnchor.constraint(equalTo: miniCoverCard.topAnchor),
            miniCoverView.leadingAnchor.constraint(equalTo: miniCoverCard.leadingAnchor),
            miniCoverView.trailingAnchor.constraint(equalTo: miniCoverCard.trailingAnchor),
            miniCoverView.bottomAnchor.constraint(equalTo: miniCoverCard.bottomAnchor),

            miniTextStack.leadingAnchor.constraint(equalTo: miniCoverCard.trailingAnchor, constant: 10),
            miniTextStack.trailingAnchor.constraint(equalTo: miniControls.leadingAnchor, constant: -6),
            miniTextStack.centerYAnchor.constraint(equalTo: miniPlayerView.centerYAnchor),

            miniControls.trailingAnchor.constraint(equalTo: miniPlayerView.trailingAnchor, constant: -8),
            miniControls.centerYAnchor.constraint(equalTo: miniPlayerView.centerYAnchor),

            miniFavoriteButton.widthAnchor.constraint(equalToConstant: 44),
            miniFavoriteButton.heightAnchor.constraint(equalToConstant: 44),
            miniPlayPauseButton.widthAnchor.constraint(equalToConstant: 44),
            miniPlayPauseButton.heightAnchor.constraint(equalToConstant: 44)
        ])

        setupPulseExperience(header: headerArea)

        let pillWidthConstraint = floatingFiltersContainer.widthAnchor.constraint(equalTo: filtersStackView.widthAnchor, constant: 12)
        pillWidthConstraint.priority = UILayoutPriority(999)
        pillWidthConstraint.isActive = true

        rebuildFiltersRow()
    }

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

    func updateCardBorders() {
        let border = cardBorderColor().resolvedColor(with: traitCollection).cgColor
        bottomPanel?.backgroundColor = cardBackgroundColor()
        bottomPanel?.layer.borderColor = border
        floatingFiltersContainer?.layer.borderColor = border
        searchBar?.searchTextField.backgroundColor = cardBackgroundColor()
        searchBar?.searchTextField.layer.borderColor = border

        miniPlayerView?.layer.borderColor = border
        miniCoverCard?.layer.borderColor = border
        miniPlayPauseButton?.layer.borderColor = border
        activeSheetView?.layer.borderColor = border

        playerGradientLayer?.frame = page2?.bounds ?? .zero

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

    // MARK: - Cylinder / Drum-Roll Fade Overlays

    func applyTableGradientMask() {
        libraryViewport.viewWithTag(7701)?.removeFromSuperview()
        libraryViewport.viewWithTag(7702)?.removeFromSuperview()

        let topFade = GradientOverlayView(fromTop: true) { [weak self] in
            self?.cardBackgroundColor() ?? .clear
        }
        topFade.tag = 7701
        libraryViewport.addSubview(topFade)

        let bottomFade = GradientOverlayView(fromTop: false) { [weak self] in
            self?.cardBackgroundColor() ?? .clear
        }
        bottomFade.tag = 7702
        libraryViewport.addSubview(bottomFade)

        page1.setNeedsLayout()
    }

    func updateTableGradientMaskFrame() {
        guard let top = page1?.viewWithTag(7701) as? GradientOverlayView,
              let bot = page1?.viewWithTag(7702) as? GradientOverlayView else { return }

        let tableFrame = tableView.frame
        let fadeHeight: CGFloat = 36

        // Position overlays precisely over the tableView edges
        top.frame = CGRect(x: tableFrame.minX, y: tableFrame.minY,
                           width: tableFrame.width, height: fadeHeight)
        bot.frame = CGRect(x: tableFrame.minX, y: tableFrame.maxY - fadeHeight,
                           width: tableFrame.width, height: fadeHeight)

        top.setNeedsLayout()
        top.layoutIfNeeded()
        bot.setNeedsLayout()
        bot.layoutIfNeeded()
    }
}

// MARK: - PlayerPageView (Edge-to-Edge Ambient Gradient Layer Backed View)

class PlayerPageView: UIView {
    override class var layerClass: AnyClass {
        return CAGradientLayer.self
    }

    var gradientLayer: CAGradientLayer {
        return layer as! CAGradientLayer
    }
}

// MARK: - GradientOverlayView Class

class GradientOverlayView: UIView {
    private let gradient = CAGradientLayer()
    private let fromTop: Bool
    private let colorProvider: () -> UIColor

    init(fromTop: Bool, colorProvider: @escaping () -> UIColor) {
        self.fromTop = fromTop
        self.colorProvider = colorProvider
        super.init(frame: .zero)
        self.isUserInteractionEnabled = false
        self.backgroundColor = .clear

        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint   = CGPoint(x: 0.5, y: 1)
        self.layer.addSublayer(gradient)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradient.frame = self.bounds

        let bg = colorProvider().resolvedColor(with: self.traitCollection)
        let transparentBg = bg.withAlphaComponent(0.0)

        if fromTop {
            // Completely smooth continuous fade from solid to transparent, eliminating any hard line
            gradient.colors = [bg.cgColor, transparentBg.cgColor]
            gradient.locations = [0.0, 1.0]
        } else {
            // Completely smooth continuous fade from transparent to solid
            gradient.colors = [transparentBg.cgColor, bg.cgColor]
            gradient.locations = [0.0, 1.0]
        }
    }
}

private extension UILabel {
}

// MARK: - Device Model Name Resolver

extension UIDevice {
    var modelName: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machineMirror = Mirror(reflecting: systemInfo.machine)
        let identifier = machineMirror.children.reduce("") { identifier, element in
            guard let value = element.value as? Int8, value != 0 else { return identifier }
            return identifier + String(UnicodeScalar(UInt8(value)))
        }

        switch identifier {
        case "iPhone14,2": return "iPhone 13 Pro"
        case "iPhone14,3": return "iPhone 13 Pro Max"
        case "iPhone14,4": return "iPhone 13 mini"
        case "iPhone14,5": return "iPhone 13"
        case "iPhone14,7": return "iPhone 14"
        case "iPhone14,8": return "iPhone 14 Plus"
        case "iPhone15,2": return "iPhone 14 Pro"
        case "iPhone15,3": return "iPhone 14 Pro Max"
        case "iPhone15,4": return "iPhone 15"
        case "iPhone15,5": return "iPhone 15 Plus"
        case "iPhone16,1": return "iPhone 15 Pro"
        case "iPhone16,2": return "iPhone 15 Pro Max"
        case "iPhone17,1": return "iPhone 16 Pro"
        case "iPhone17,2": return "iPhone 16 Pro Max"
        case "iPhone17,3": return "iPhone 16"
        case "iPhone17,4": return "iPhone 16 Plus"
        case "iPhone17,5": return "iPhone 16e"
        case "i386", "x86_64", "arm64":
            if let simModel = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
                return "Simulator (\(simModel))"
            }
            return "iPhone Simulator"
        default:
            return identifier.isEmpty ? UIDevice.current.model : identifier
        }
    }
}

// MARK: - Color Interpolator

func interpolateColor(from: UIColor, to: UIColor, progress: CGFloat) -> UIColor {
    var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
    var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0

    from.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
    to.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)

    let p = max(0.0, min(1.0, progress))
    return UIColor(
        red: r1 + (r2 - r1) * p,
        green: g1 + (g2 - g1) * p,
        blue: b1 + (b2 - b1) * p,
        alpha: a1 + (a2 - a1) * p
    )
}

// MARK: - UIContextMenuInteractionDelegate (Mini Player)

extension ViewController: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let index = playback.index, index < filteredTracks.count else { return nil }
        let track = filteredTracks[index]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            return self?.makeTrackContextMenu(for: track, at: index, isPlayer: true)
        }
    }
}




/// Shared custom icons for player controls and library actions.
/// The asset vectors retain their original canvas and render at the button size.
