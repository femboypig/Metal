import PlayerUI
import Design
import Player
import Library
//
//  ViewController+BottomSheet.swift
//  Metal
//

import UIKit
import AVFoundation

extension ViewController {

    // MARK: - Custom Bottom Sheet Presentation Engine (Floating Island Capsule style)
    
    func presentCustomBottomSheet(title: String, subtitle: String? = nil, artwork: UIImage? = nil, items: [BottomSheetItem]) {
        dismissActiveSheet { [weak self] in
            guard let self = self else { return }
            self.setupAndPresentSheet(title: title, subtitle: subtitle, artwork: artwork, items: items)
        }
    }
    
    func setupAndPresentSheet(title: String, subtitle: String?, artwork: UIImage? = nil, items: [BottomSheetItem]) {
        let dimmedBg = UIView()
        dimmedBg.translatesAutoresizingMaskIntoConstraints = false
        dimmedBg.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        dimmedBg.alpha = 0.0
        view.addSubview(dimmedBg)
        
        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissCustomBottomSheet))
        dimmedBg.addGestureRecognizer(tap)
        
        let sheetView = UIView()
        sheetView.translatesAutoresizingMaskIntoConstraints = false
        sheetView.backgroundColor = cardBackgroundColor()
        sheetView.layer.cornerRadius = 24
        sheetView.layer.borderWidth = 1.0
        sheetView.layer.borderColor = cardBorderColor().cgColor
        sheetView.layer.shadowColor = UIColor.black.cgColor
        sheetView.layer.shadowOffset = CGSize(width: 0, height: 8)
        sheetView.layer.shadowOpacity = 0.12
        sheetView.layer.shadowRadius = 14
        sheetView.clipsToBounds = false
        view.addSubview(sheetView)
        
        let contentStack = UIStackView()
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 0
        contentStack.alignment = .fill
        sheetView.addSubview(contentStack)
        
        // 1. Top Drag Handle Pill
        let handleContainer = UIView()
        handleContainer.translatesAutoresizingMaskIntoConstraints = false
        let grabber = UIView()
        grabber.translatesAutoresizingMaskIntoConstraints = false
        grabber.backgroundColor = cardBorderColor().withAlphaComponent(0.7)
        grabber.layer.cornerRadius = 2.5
        handleContainer.addSubview(grabber)
        contentStack.addArrangedSubview(handleContainer)
        
        NSLayoutConstraint.activate([
            handleContainer.heightAnchor.constraint(equalToConstant: 16),
            grabber.centerXAnchor.constraint(equalTo: handleContainer.centerXAnchor),
            grabber.topAnchor.constraint(equalTo: handleContainer.topAnchor, constant: 8),
            grabber.widthAnchor.constraint(equalToConstant: 36),
            grabber.heightAnchor.constraint(equalToConstant: 5)
        ])
        
        // 2. Header (with optional artwork thumbnail)
        let titleHeader = UIView()
        titleHeader.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(titleHeader)
        
        let headerContentStack = UIStackView()
        headerContentStack.translatesAutoresizingMaskIntoConstraints = false
        headerContentStack.axis = .horizontal
        headerContentStack.spacing = 14
        headerContentStack.alignment = .center
        titleHeader.addSubview(headerContentStack)
        
        do {
            let artView = GlassArtworkImageView()
            artView.setArtwork(artwork, seed: title)
            artView.translatesAutoresizingMaskIntoConstraints = false
            artView.contentMode = .scaleAspectFill
            artView.layer.cornerRadius = 10
            artView.clipsToBounds = true
            artView.layer.borderWidth = 0.5
            artView.layer.borderColor = cardBorderColor().cgColor
            headerContentStack.addArrangedSubview(artView)
            
            NSLayoutConstraint.activate([
                artView.widthAnchor.constraint(equalToConstant: 48),
                artView.heightAnchor.constraint(equalToConstant: 48)
            ])
        }
        
        let textStack = UIStackView()
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.alignment = .leading
        headerContentStack.addArrangedSubview(textStack)
        
        let titleLabel = UILabel()
        titleLabel.font = UIFont(name: "Georgia-Bold", size: 16) ?? .boldSystemFont(ofSize: 16)
        titleLabel.textColor = primaryTextColor()
        titleLabel.text = title
        titleLabel.numberOfLines = 1
        textStack.addArrangedSubview(titleLabel)
        
        if let sub = subtitle {
            let subLabel = UILabel()
            subLabel.font = UIFont(name: "Georgia-Italic", size: 12) ?? .italicSystemFont(ofSize: 12)
            subLabel.textColor = secondaryTextColor()
            subLabel.text = sub
            subLabel.numberOfLines = 1
            textStack.addArrangedSubview(subLabel)
        }
        
        NSLayoutConstraint.activate([
            headerContentStack.topAnchor.constraint(equalTo: titleHeader.topAnchor, constant: 6),
            headerContentStack.leadingAnchor.constraint(equalTo: titleHeader.leadingAnchor, constant: 20),
            headerContentStack.trailingAnchor.constraint(equalTo: titleHeader.trailingAnchor, constant: -20),
            headerContentStack.bottomAnchor.constraint(equalTo: titleHeader.bottomAnchor, constant: -14)
        ])
        
        let headerDivider = UIView()
        headerDivider.backgroundColor = cardBorderColor()
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(headerDivider)
        headerDivider.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        
        // 3. Action Items
        for (index, item) in items.enumerated() {
            let btnContainer = UIView()
            btnContainer.translatesAutoresizingMaskIntoConstraints = false
            contentStack.addArrangedSubview(btnContainer)
            
            let btn = UIButton(type: .custom)
            btn.translatesAutoresizingMaskIntoConstraints = false
            btnContainer.addSubview(btn)
            
            let elementStack = UIStackView()
            elementStack.translatesAutoresizingMaskIntoConstraints = false
            elementStack.axis = .horizontal
            elementStack.spacing = 14
            elementStack.alignment = .center
            elementStack.distribution = .fill
            elementStack.isUserInteractionEnabled = false
            btn.addSubview(elementStack)
            
            // Icon Pill Container
            let iconBox = UIView()
            iconBox.translatesAutoresizingMaskIntoConstraints = false
            iconBox.layer.cornerRadius = 9
            iconBox.backgroundColor = item.isDestructive
                ? UIColor.systemRed.withAlphaComponent(0.12)
                : cardBorderColor().withAlphaComponent(0.4)
            elementStack.addArrangedSubview(iconBox)
            
            let icon = UIImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.contentMode = .scaleAspectFit
            icon.tintColor = item.isDestructive ? .systemRed : primaryTextColor()
            icon.image = item.iconName == "plus" ? PlaybackIcon.plus.image(size: 16) : UIImage(systemName: item.iconName)
            iconBox.addSubview(icon)
            
            NSLayoutConstraint.activate([
                iconBox.widthAnchor.constraint(equalToConstant: 32),
                iconBox.heightAnchor.constraint(equalToConstant: 32),
                icon.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
                icon.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16)
            ])
            
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = UIFont(name: "Georgia-Bold", size: 14) ?? .boldSystemFont(ofSize: 14)
            label.textColor = item.isDestructive ? .systemRed : primaryTextColor()
            label.text = item.title
            label.textAlignment = .left
            elementStack.addArrangedSubview(label)
            
            if !item.isDestructive {
                let chevron = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
                chevron.translatesAutoresizingMaskIntoConstraints = false
                chevron.contentMode = .scaleAspectFit
                chevron.tintColor = secondaryTextColor().withAlphaComponent(0.4)
                chevron.setContentHuggingPriority(.required, for: .horizontal)
                elementStack.addArrangedSubview(chevron)
            }
            
            NSLayoutConstraint.activate([
                btn.topAnchor.constraint(equalTo: btnContainer.topAnchor),
                btn.bottomAnchor.constraint(equalTo: btnContainer.bottomAnchor),
                btn.leadingAnchor.constraint(equalTo: btnContainer.leadingAnchor),
                btn.trailingAnchor.constraint(equalTo: btnContainer.trailingAnchor),
                btn.heightAnchor.constraint(equalToConstant: 52),
                
                elementStack.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 20),
                elementStack.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -20),
                elementStack.topAnchor.constraint(equalTo: btn.topAnchor),
                elementStack.bottomAnchor.constraint(equalTo: btn.bottomAnchor)
            ])
            
            btn.addTarget(self, action: #selector(bottomSheetItemTapped(_:)), for: .touchUpInside)
            objc_setAssociatedObject(btn, &ViewController.categoryAssociationKey, item, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            
            if index < items.count - 1 {
                let div = UIView()
                div.backgroundColor = cardBorderColor()
                div.translatesAutoresizingMaskIntoConstraints = false
                contentStack.addArrangedSubview(div)
                div.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
            }
        }
        
        self.activeDimmedBg = dimmedBg
        self.activeSheetView = sheetView
        
        self.activeSheetBottomConstraint = sheetView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: 500)
        
        NSLayoutConstraint.activate([
            dimmedBg.topAnchor.constraint(equalTo: view.topAnchor),
            dimmedBg.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimmedBg.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimmedBg.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            
            sheetView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            sheetView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            self.activeSheetBottomConstraint!,
            
            contentStack.topAnchor.constraint(equalTo: sheetView.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: sheetView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: sheetView.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: sheetView.bottomAnchor, constant: -8)
        ])
        
        view.layoutIfNeeded()
        
        self.activeSheetBottomConstraint?.constant = -16
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.5, options: [], animations: {
            dimmedBg.alpha = 1.0
            self.view.layoutIfNeeded()
        }, completion: nil)
    }
    
    @objc func bottomSheetItemTapped(_ sender: UIButton) {
        guard let item = objc_getAssociatedObject(sender, &ViewController.categoryAssociationKey) as? BottomSheetItem else { return }
        dismissActiveSheet {
            item.action()
        }
    }
    
    // MARK: - Native Context Menus (Track & Player)
    
    func makeTrackContextMenu(for track: Track, at index: Int, isPlayer: Bool = false) -> UIMenu {
        var actions: [UIMenuElement] = []
        
        if isPlayer {
            let vibe = UIAction(title: "Play more like that", image: UIImage(systemName: "dot.radiowaves.left.and.right")) { [weak self] _ in
                self?.continueTrackVibe(from: track)
            }
            actions.append(UIMenu(options: .displayInline, children: [vibe]))
        }

        // 1. Play / Pause Action
        if !isPlayer {
            let isCurrent = (playback.audio != nil && playback.audio?.url == track.url && playback.audio?.isPlaying == true)
            let playTitle = isCurrent ? "Pause" : "Play"
            let playIcon: PlaybackIcon = isCurrent ? .pause : .play
            let playAction = UIAction(title: playTitle, image: playIcon.image(size: 20)) { [weak self] _ in
                guard let self = self else { return }
                if isCurrent {
                    self.playPauseTapped()
                } else if index < self.filteredTracks.count {
                    let indexPath = IndexPath(row: index, section: 0)
                    self.tableView(self.tableView, didSelectRowAt: indexPath)
                }
            }
            actions.append(playAction)
        }
        
        // 2. Add to Playlist Submenu
        var playlistElements: [UIMenuElement] = []
        let sortedPlaylists = library.playlists.keys.sorted()
        for name in sortedPlaylists {
            let inPlaylist = library.playlists[name]?.contains(track.url.lastPathComponent) == true
            let icon = inPlaylist ? "checkmark" : "music.note.list"
            let item = UIAction(title: name, image: UIImage(systemName: icon)) { [weak self] _ in
                self?.addTrackToPlaylist(track: track, playlistName: name)
            }
            playlistElements.append(item)
        }
        
        let newPlaylistAction = UIAction(title: "New Playlist...", image: PlaybackIcon.plus.image(size: 20)) { [weak self] _ in
            self?.presentCustomInputSheet(title: "New Playlist", placeholder: "Playlist Name", submitTitle: "Create") { [weak self] name in
                self?.library.playlists[name] = [track.url.lastPathComponent]
                self?.savePlaylists()
                self?.rebuildFiltersRow()
                self?.showToast(message: "Created and added to \(name)", success: true)
            }
        }
        playlistElements.append(newPlaylistAction)
        
        let playlistMenu = UIMenu(title: "Add to Playlist", image: PlaybackIcon.plusCircle.image(size: 17), children: playlistElements)
        actions.append(playlistMenu)
        
        // 3. Share Song
        let shareAction = UIAction(title: "Share Song", image: PlaybackIcon.share.image(size: 17)) { [weak self] _ in
            self?.shareTrack(track)
        }
        actions.append(shareAction)
        
        // 4. Sleep Timer
        let sleepTitle = playback.sleep.endDate.map { $0 > Date() ? "Sleep Timer · On" : "Sleep Timer" } ?? "Sleep Timer"
        let sleepTimerAction = UIAction(title: sleepTitle, image: PlaybackIcon.sleep.image(size: 17)) { [weak self] _ in
            self?.showSleepTimerSelector()
        }
        actions.append(sleepTimerAction)
        
        // 5. Remove from Playlist (if activeFilter is playlist)
        if case .playlist(let playlistName) = activeFilter {
            let removeAction = UIAction(title: "Remove from \(playlistName)", image: UIImage(systemName: "minus.circle"), attributes: .destructive) { [weak self] _ in
                self?.removeFromPlaylist(track: track, name: playlistName)
            }
            actions.append(removeAction)
        }
        
        // 6. Delete Song
        let deleteAction = UIAction(title: "Delete Song", image: PlaybackIcon.trash.image(size: 17), attributes: .destructive) { [weak self] _ in
            self?.deleteTrack(track: track)
        }
        actions.append(deleteAction)
        
        let menu = UIMenu(title: track.title, children: actions)
        if #available(iOS 15.0, *) {
            menu.subtitle = track.artist
        }
        return menu
    }
    
    func makePlayerOptionsMenu() -> UIMenu {
        guard let track = currentPlaybackTrack() else {
            return UIMenu(title: "Options", children: [])
        }
        let index = filteredTracks.firstIndex { $0.url == track.url } ?? 0
        let existing = makeTrackContextMenu(for: track, at: index, isPlayer: true)
        return UIMenu(title: existing.title, children: [lyricsMenu()] + existing.children)
    }
    
    func updatePlayerOptionsMenu() {
        playerOptionsButton?.menu = makePlayerOptionsMenu()
    }
    
    func addTrackToPlaylist(track: Track, playlistName name: String) {
        var list = library.playlists[name] ?? []
        let filename = track.url.lastPathComponent
        if !list.contains(filename) {
            list.append(filename)
            library.playlists[name] = list
            savePlaylists()
            showToast(message: "Added to \(name)", success: true)
        } else {
            showToast(message: "Already in \(name)", success: false)
        }
    }
    
    func shareTrack(_ track: Track) {
        let shareVC = UIActivityViewController(activityItems: [track.url], applicationActivities: nil)
        present(shareVC, animated: true)
    }
    
    @objc func optionsTapped() {
        updatePlayerOptionsMenu()
    }
    
    // MARK: - Dedicated Up Next Queue Sheet
    
    func presentQueueSheet() {
        dismissActiveSheet { [weak self] in
            guard let self = self else { return }
            self.setupAndPresentQueueSheet()
        }
    }
    
    private func setupAndPresentQueueSheet() {
        let queue = currentQueue
        let dimmedBg = UIView()
        dimmedBg.translatesAutoresizingMaskIntoConstraints = false
        dimmedBg.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        dimmedBg.alpha = 0.0
        view.addSubview(dimmedBg)
        
        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissCustomBottomSheet))
        dimmedBg.addGestureRecognizer(tap)
        
        let sheetView = UIView()
        sheetView.translatesAutoresizingMaskIntoConstraints = false
        sheetView.backgroundColor = cardBackgroundColor()
        sheetView.layer.cornerRadius = 24
        sheetView.layer.borderWidth = 1.0
        sheetView.layer.borderColor = cardBorderColor().cgColor
        sheetView.layer.shadowColor = UIColor.black.cgColor
        sheetView.layer.shadowOffset = CGSize(width: 0, height: 8)
        sheetView.layer.shadowOpacity = 0.12
        sheetView.layer.shadowRadius = 14
        sheetView.clipsToBounds = false
        view.addSubview(sheetView)
        
        // Grabber
        let grabber = UIView()
        grabber.translatesAutoresizingMaskIntoConstraints = false
        grabber.backgroundColor = cardBorderColor().withAlphaComponent(0.7)
        grabber.layer.cornerRadius = 2.5
        sheetView.addSubview(grabber)
        
        // Header
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont(name: "Georgia-Bold", size: 17) ?? .boldSystemFont(ofSize: 17)
        titleLabel.textColor = primaryTextColor()
        titleLabel.text = "Up Next Queue"
        sheetView.addSubview(titleLabel)
        
        let subLabel = UILabel()
        subLabel.translatesAutoresizingMaskIntoConstraints = false
        subLabel.font = UIFont(name: "Georgia-Italic", size: 12) ?? .italicSystemFont(ofSize: 12)
        subLabel.textColor = secondaryTextColor()
        subLabel.text = "\(queue.count) songs in queue"
        queueSheetCountLabel = subLabel
        sheetView.addSubview(subLabel)
        
        let closeBtn = UIButton(type: .system)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)), for: .normal)
        closeBtn.tintColor = secondaryTextColor().withAlphaComponent(0.7)
        closeBtn.addTarget(self, action: #selector(dismissCustomBottomSheet), for: .touchUpInside)
        sheetView.addSubview(closeBtn)
        
        let divider = UIView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.backgroundColor = cardBorderColor()
        sheetView.addSubview(divider)
        
        // Queue Table View
        let queueTable = UITableView()
        queueTable.translatesAutoresizingMaskIntoConstraints = false
        queueTable.backgroundColor = .clear
        queueTable.separatorStyle = .none
        queueTable.showsVerticalScrollIndicator = true
        queueTable.register(TrackCell.self, forCellReuseIdentifier: TrackCell.identifier)
        sheetView.addSubview(queueTable)
        
        queueSheetTable = queueTable
        let dataSource = QueueSheetDataSource(
            queue: { [weak self] in self?.currentQueue ?? [] },
            render: { [weak self] cell, track, row in
                guard let self else { return }
                cell.configure(with: track, index: row, isPlaying: self.playback.audio?.url == track.url,
                    colors: self.trackCellStyle, duration: self.formatTime(track.duration))
            }
        ) { [weak self] track, index in
            guard let self, self.currentQueue.indices.contains(index), self.currentQueue[index].url == track.url else { return }
            self.recordManualSelection(for: track)
            self.playback.index = index
            if self.playback.shuffle { self.rebuildShuffleQueue() }
            self.playCurrentTrack()
            self.dismissActiveSheet()
        }
        queueTable.dataSource = dataSource
        queueTable.delegate = dataSource
        objc_setAssociatedObject(queueTable, &ViewController.categoryAssociationKey, dataSource, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        
        // Scroll to currently playing row if possible
        if let currentIdx = playback.index, currentIdx < queue.count {
            DispatchQueue.main.async {
                queueTable.scrollToRow(at: IndexPath(row: currentIdx, section: 0), at: .middle, animated: false)
            }
        }
        
        let tableHeight: CGFloat = min(440, max(200, CGFloat(queue.count) * 56))
        
        self.activeDimmedBg = dimmedBg
        self.activeSheetView = sheetView
        self.activeSheetBottomConstraint = sheetView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: 600)
        
        NSLayoutConstraint.activate([
            dimmedBg.topAnchor.constraint(equalTo: view.topAnchor),
            dimmedBg.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimmedBg.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimmedBg.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            
            sheetView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            sheetView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            self.activeSheetBottomConstraint!,
            
            grabber.centerXAnchor.constraint(equalTo: sheetView.centerXAnchor),
            grabber.topAnchor.constraint(equalTo: sheetView.topAnchor, constant: 8),
            grabber.widthAnchor.constraint(equalToConstant: 36),
            grabber.heightAnchor.constraint(equalToConstant: 5),
            
            titleLabel.topAnchor.constraint(equalTo: grabber.bottomAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: sheetView.leadingAnchor, constant: 20),
            
            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subLabel.leadingAnchor.constraint(equalTo: sheetView.leadingAnchor, constant: 20),
            
            closeBtn.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: sheetView.trailingAnchor, constant: -16),
            closeBtn.widthAnchor.constraint(equalToConstant: 32),
            closeBtn.heightAnchor.constraint(equalToConstant: 32),
            
            divider.topAnchor.constraint(equalTo: subLabel.bottomAnchor, constant: 12),
            divider.leadingAnchor.constraint(equalTo: sheetView.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: sheetView.trailingAnchor),
            divider.heightAnchor.constraint(equalToConstant: 0.5),
            
            queueTable.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 4),
            queueTable.leadingAnchor.constraint(equalTo: sheetView.leadingAnchor),
            queueTable.trailingAnchor.constraint(equalTo: sheetView.trailingAnchor),
            queueTable.heightAnchor.constraint(equalToConstant: tableHeight),
            queueTable.bottomAnchor.constraint(equalTo: sheetView.bottomAnchor, constant: -16)
        ])
        
        view.layoutIfNeeded()
        
        self.activeSheetBottomConstraint?.constant = -16
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0.5, options: [], animations: {
            dimmedBg.alpha = 1.0
            self.view.layoutIfNeeded()
        }, completion: nil)
    }

    // MARK: - Custom Modal TextInput Sheet Presentation (Floating Island Capsule style)
    
    func presentCustomInputSheet(title: String, placeholder: String, submitTitle: String, onSubmit: @escaping (String) -> Void) {
        dismissActiveSheet { [weak self] in
            guard let self = self else { return }
            self.setupAndPresentInputSheet(title: title, placeholder: placeholder, submitTitle: submitTitle, onSubmit: onSubmit)
        }
    }
    
    func setupAndPresentInputSheet(title: String, placeholder: String, submitTitle: String, onSubmit: @escaping (String) -> Void) {
        let dimmedBg = UIView()
        dimmedBg.translatesAutoresizingMaskIntoConstraints = false
        dimmedBg.backgroundColor = UIColor.black.withAlphaComponent(0.4)
        dimmedBg.alpha = 0.0
        view.addSubview(dimmedBg)
        
        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissCustomBottomSheet))
        dimmedBg.addGestureRecognizer(tap)
        
        let sheetView = UIView()
        sheetView.translatesAutoresizingMaskIntoConstraints = false
        sheetView.backgroundColor = cardBackgroundColor()
        sheetView.layer.cornerRadius = 24
        sheetView.layer.borderWidth = 1.0
        sheetView.layer.borderColor = cardBorderColor().cgColor
        
        sheetView.layer.shadowColor = UIColor.black.cgColor
        sheetView.layer.shadowOffset = CGSize(width: 0, height: 8)
        sheetView.layer.shadowOpacity = 0.12
        sheetView.layer.shadowRadius = 14
        sheetView.clipsToBounds = false
        view.addSubview(sheetView)
        
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont(name: "Georgia-Bold", size: 17) ?? .boldSystemFont(ofSize: 17)
        titleLabel.textColor = primaryTextColor()
        titleLabel.text = title
        titleLabel.textAlignment = .left
        sheetView.addSubview(titleLabel)
        
        let textField = UITextField()
        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.backgroundColor = primaryBackgroundColor()
        textField.textColor = primaryTextColor()
        textField.font = UIFont(name: "Georgia-Italic", size: 15) ?? .italicSystemFont(ofSize: 15)
        textField.placeholder = placeholder
        textField.borderStyle = .none
        textField.layer.cornerRadius = 12
        textField.layer.borderWidth = 1.0
        textField.layer.borderColor = cardBorderColor().cgColor
        
        let paddingView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 44))
        textField.leftView = paddingView
        textField.leftViewMode = .always
        sheetView.addSubview(textField)
        
        let buttonStack = UIStackView()
        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .horizontal
        buttonStack.spacing = 12
        buttonStack.distribution = .fillEqually
        sheetView.addSubview(buttonStack)
        
        let cancelBtn = UIButton(type: .system)
        cancelBtn.setTitle("Cancel", for: .normal)
        cancelBtn.titleLabel?.font = UIFont(name: "Georgia-Bold", size: 14) ?? .boldSystemFont(ofSize: 14)
        cancelBtn.setTitleColor(secondaryTextColor(), for: .normal)
        cancelBtn.layer.cornerRadius = 14
        cancelBtn.layer.borderWidth = 1.0
        cancelBtn.layer.borderColor = cardBorderColor().cgColor
        cancelBtn.addTarget(self, action: #selector(dismissCustomBottomSheet), for: .touchUpInside)
        buttonStack.addArrangedSubview(cancelBtn)
        
        let submitBtn = UIButton(type: .custom)
        submitBtn.setTitle(submitTitle, for: .normal)
        submitBtn.titleLabel?.font = UIFont(name: "Georgia-Bold", size: 14) ?? .boldSystemFont(ofSize: 14)
        submitBtn.setTitleColor(primaryButtonTextColor(), for: .normal)
        submitBtn.backgroundColor = primaryButtonColor()
        submitBtn.layer.cornerRadius = 14
        buttonStack.addArrangedSubview(submitBtn)
        
        let wrapper = InputSubmitWrapper(onSubmit)
        objc_setAssociatedObject(submitBtn, &ViewController.categoryAssociationKey, wrapper, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        objc_setAssociatedObject(submitBtn, &ViewController.textAssociationKey, textField, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        submitBtn.addTarget(self, action: #selector(customInputSubmitted(_:)), for: .touchUpInside)
        
        self.activeDimmedBg = dimmedBg
        self.activeSheetView = sheetView
        self.activeSheetBottomConstraint = sheetView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: 450)
        
        NSLayoutConstraint.activate([
            dimmedBg.topAnchor.constraint(equalTo: view.topAnchor),
            dimmedBg.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimmedBg.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimmedBg.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            
            sheetView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            sheetView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            self.activeSheetBottomConstraint!,
            
            titleLabel.topAnchor.constraint(equalTo: sheetView.topAnchor, constant: 22),
            titleLabel.leadingAnchor.constraint(equalTo: sheetView.leadingAnchor, constant: 20),
            titleLabel.trailingAnchor.constraint(equalTo: sheetView.trailingAnchor, constant: -20),
            
            textField.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 16),
            textField.leadingAnchor.constraint(equalTo: sheetView.leadingAnchor, constant: 20),
            textField.trailingAnchor.constraint(equalTo: sheetView.trailingAnchor, constant: -20),
            textField.heightAnchor.constraint(equalToConstant: 44),
            
            buttonStack.topAnchor.constraint(equalTo: textField.bottomAnchor, constant: 16),
            buttonStack.leadingAnchor.constraint(equalTo: sheetView.leadingAnchor, constant: 20),
            buttonStack.trailingAnchor.constraint(equalTo: sheetView.trailingAnchor, constant: -20),
            buttonStack.heightAnchor.constraint(equalToConstant: 44),
            buttonStack.bottomAnchor.constraint(equalTo: sheetView.bottomAnchor, constant: -20)
        ])
        
        view.layoutIfNeeded()
        
        self.activeSheetBottomConstraint?.constant = -16
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.5, options: [], animations: {
            dimmedBg.alpha = 1.0
            self.view.layoutIfNeeded()
        }) { _ in
            textField.becomeFirstResponder()
        }
    }
    
    @objc func customInputSubmitted(_ sender: UIButton) {
        guard let wrapper = objc_getAssociatedObject(sender, &ViewController.categoryAssociationKey) as? InputSubmitWrapper,
              let textField = objc_getAssociatedObject(sender, &ViewController.textAssociationKey) as? UITextField,
              let text = textField.text, !text.isEmpty else { return }
        
        dismissActiveSheet {
            wrapper.action(text)
        }
    }
    
    func dismissActiveSheet(completion: (() -> Void)? = nil) {
        guard let bg = activeDimmedBg, let sheet = activeSheetView else {
            completion?()
            return
        }
        
        activeSheetBottomConstraint?.constant = 650
        UIView.animate(withDuration: 0.28, delay: 0, options: .curveEaseIn, animations: {
            bg.alpha = 0.0
            self.view.layoutIfNeeded()
        }) { _ in
            bg.removeFromSuperview()
            sheet.removeFromSuperview()
            self.activeDimmedBg = nil
            self.activeSheetView = nil
            self.activeSheetBottomConstraint = nil
            completion?()
        }
    }
    
    @objc func dismissCustomBottomSheet() {
        dismissActiveSheet()
    }
    
    
    // MARK: - Circular Sleep Timer
    
    func showSleepTimerSelector() {
        presentCircularSleepTimerSheet()
    }
    
    
    func presentCircularSleepTimerSheet() {
        dismissActiveSheet { [weak self] in
            guard let self, self.presentedViewController == nil else { return }
            let controller = TimerSheet()
            controller.endDate = self.playback.sleep.endDate
            controller.onStart = { [weak self] minutes in self?.startSleepTimer(minutes: minutes) }
            controller.onCancel = { [weak self] in self?.cancelSleepTimer() }
            controller.modalPresentationStyle = .pageSheet
            if let sheet = controller.sheetPresentationController {
                if #available(iOS 16.0, *) {
                    let height: CGFloat = controller.endDate.map { $0 > Date() } == true ? 528 : 476
                    sheet.detents = [.custom(identifier: .init("sleepTimer")) { context in
                        min(height, context.maximumDetentValue)
                    }]
                } else {
                    sheet.detents = [.medium(), .large()]
                }
                sheet.prefersScrollingExpandsWhenScrolledToEdge = false
                sheet.prefersGrabberVisible = true
                sheet.preferredCornerRadius = 32
            }
            self.present(controller, animated: true)
        }
    }

    func startSleepTimer(minutes: Double) {
        guard playback.sleep.schedule(minutes: minutes, expiring: { [weak self] in
            self?.stopPlaybackDueToSleepTimer()
        }) else { return }

        let message: String
        if minutes < 60 {
            message = "Sleep timer set for \(Int(minutes)) minutes"
        } else if Int(minutes) % 60 == 0 {
            let hours = Int(minutes / 60)
            message = "Sleep timer set for \(hours) \(hours == 1 ? "hour" : "hours")"
        } else {
            let hours = Int(minutes) / 60
            let remainderMins = Int(minutes) % 60
            message = "Sleep timer set for \(hours)h \(remainderMins)m"
        }
        updatePlayerOptionsMenu()
        showToast(message: message, success: true)
    }
    
    func cancelSleepTimer() {
        playback.sleep.cancel()
        updatePlayerOptionsMenu()
        showToast(message: "Sleep timer cancelled", success: true)
    }
    
    func cancelSleepFade() { playback.sleep.cancelFade() }

    func finishSleepTimerStop(for player: AVAudioPlayer) {
        updateListeningTelemetry(with: player)
        finishListeningTelemetry(completed: false, skipped: false,
            progress: player.duration > 0 ? player.currentTime / player.duration : 0,
            reason: .sleepTimer)
        player.pause()
        cancelSleepFade()
        playback.progressTimer?.invalidate()
        savePlaybackState()
        playPauseButton.setImage(PlaybackIcon.play.image(size: 24), for: .normal)
        stopArtworkAnimation()
        updateNowPlayingInfo()
        updateMiniPlayerUI()
    }

    func stopPlaybackDueToSleepTimer() {
        match.activation = nil
        playback.cancelLoad()
        guard !playback.sleep.isFading else { return }
        playback.sleep.clearDeadline()
        updatePlayerOptionsMenu()
        guard let player = playback.audio, player.isPlaying else { return }
        if playback.transition.isTransitioning { playback.transition.cancel(keeping: player) }
        playback.sleep.fade(player, current: { [weak self] in self?.playback.audio }) { [weak self] player in
            self?.finishSleepTimerStop(for: player)
        }
    }

}

// MARK: - Queue Sheet Data Source Helper

private final class QueueSheetDataSource: NSObject, UITableViewDataSource, UITableViewDelegate {
    private let queue: () -> [Track]
    private let render: (TrackCell, Track, Int) -> Void
    private let onSelect: (Track, Int) -> Void

    init(queue: @escaping () -> [Track], render: @escaping (TrackCell, Track, Int) -> Void,
         onSelect: @escaping (Track, Int) -> Void) {
        self.queue = queue
        self.render = render
        self.onSelect = onSelect
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { queue().count }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat { 56 }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: TrackCell.identifier, for: indexPath) as? TrackCell else {
            return UITableViewCell()
        }
        let tracks = queue()
        if tracks.indices.contains(indexPath.row) { render(cell, tracks[indexPath.row], indexPath.row) }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let tracks = queue()
        guard tracks.indices.contains(indexPath.row) else { return }
        onSelect(tracks[indexPath.row], indexPath.row)
    }
}
