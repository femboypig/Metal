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
    func setupPage1Library() {
        page1.backgroundColor = Theme.background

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
        bottomPanel.backgroundColor = Theme.card
        bottomPanel.layer.cornerRadius = 28
        bottomPanel.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        bottomPanel.layer.borderWidth = 0
        bottomPanel.layer.borderColor = Theme.border.cgColor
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
        floatingFiltersContainer.layer.borderColor = Theme.border.cgColor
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
        searchBar.searchTextField.backgroundColor = Theme.card
        searchBar.searchTextField.textColor = Theme.text
        searchBar.searchTextField.leftView?.tintColor = Theme.secondaryText
        searchBar.searchTextField.layer.cornerRadius = 15
        searchBar.searchTextField.clipsToBounds = true
        searchBar.searchTextField.layer.borderWidth = 0.5
        searchBar.searchTextField.layer.borderColor = Theme.border.cgColor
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
        titleLabel.textColor = Theme.text
        titleLabel.text = "Metal."
        page1.addSubview(titleLabel)

        importButton = UIButton(type: .system)
        importButton.translatesAutoresizingMaskIntoConstraints = false
        let importImage = PlaybackIcon.plus.image(size: 19)
        if #available(iOS 26.0, *) {
            var configuration = UIButton.Configuration.glass()
            configuration.image = importImage
            configuration.baseForegroundColor = Theme.text
            importButton.configuration = configuration
        } else {
            importButton.setImage(importImage, for: .normal)
            importButton.tintColor = Theme.text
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
            miniPlayerView.backgroundColor = Theme.miniPlayer
            miniPlayerView.layer.borderWidth = 1
            miniPlayerView.layer.borderColor = Theme.border.resolvedColor(with: traitCollection).cgColor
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
        miniTitleLabel.textColor = Theme.text
        miniTitleLabel.text = "No Track Selected"
        miniTextStack.addArrangedSubview(miniTitleLabel)

        miniArtistLabel = UILabel()
        miniArtistLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: UIFont(name: "Georgia", size: 12) ?? .systemFont(ofSize: 12), maximumPointSize: 15)
        miniArtistLabel.adjustsFontForContentSizeCategory = true
        miniArtistLabel.numberOfLines = 1
        miniArtistLabel.lineBreakMode = .byTruncatingTail
        miniArtistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        miniArtistLabel.textColor = Theme.secondaryText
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
        miniFavoriteButton.tintColor = Theme.text
        miniFavoriteButton.setImage(PlaybackIcon.heartOutline.image(size: 22), for: .normal)
        miniFavoriteButton.accessibilityLabel = "Add to Favorites"
        miniFavoriteButton.addTarget(self, action: #selector(miniFavoriteTapped), for: .touchUpInside)
        miniControls.addArrangedSubview(miniFavoriteButton)

        miniPlayPauseButton = UIButton(type: .custom)
        miniPlayPauseButton.translatesAutoresizingMaskIntoConstraints = false
        miniPlayPauseButton.tintColor = Theme.text
        miniPlayPauseButton.layer.cornerRadius = 0
        miniPlayPauseButton.layer.borderWidth = 0
        miniPlayPauseButton.backgroundColor = .clear
        miniPlayPauseButton.accessibilityLabel = "Play"
        miniPlayPauseButton.setImage(PlaybackIcon.play.image(size: 22), for: .normal)
        miniPlayPauseButton.addTarget(self, action: #selector(playPauseTapped), for: .touchUpInside)
        miniControls.addArrangedSubview(miniPlayPauseButton)

        libraryTopConstraint = libraryViewport.topAnchor.constraint(equalTo: page1.safeAreaLayoutGuide.topAnchor, constant: 82)
        libraryCollapsedTopConstraint = libraryViewport.topAnchor.constraint(equalTo: miniPlayerView.topAnchor,
            constant: -CGFloat(DrawerGeometry.collapsedTopSpacing))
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
            miniPlayerView.bottomAnchor.constraint(equalTo: page1.safeAreaLayoutGuide.bottomAnchor, constant: -CGFloat(DrawerGeometry.miniPlayerBottomSpacing)),
            miniPlayerView.heightAnchor.constraint(equalToConstant: CGFloat(DrawerGeometry.miniPlayerHeight)),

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

    func applyTableGradientMask() {
        libraryViewport.viewWithTag(7701)?.removeFromSuperview()
        libraryViewport.viewWithTag(7702)?.removeFromSuperview()

        let topFade = EdgeFade(fromTop: true, color: Theme.card)
        topFade.tag = 7701
        libraryViewport.addSubview(topFade)

        let bottomFade = EdgeFade(fromTop: false, color: Theme.card)
        bottomFade.tag = 7702
        libraryViewport.addSubview(bottomFade)

        page1.setNeedsLayout()
    }

    func updateTableGradientMaskFrame() {
        guard let top = page1?.viewWithTag(7701) as? EdgeFade,
              let bot = page1?.viewWithTag(7702) as? EdgeFade else { return }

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
