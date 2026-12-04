import PlayerUI
import Design
import Player
import Library
import UIKit
import AVFoundation

extension ViewController {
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
        sheetView.backgroundColor = Theme.card
        sheetView.layer.cornerRadius = 24
        sheetView.layer.borderWidth = 1.0
        sheetView.layer.borderColor = Theme.border.cgColor
        sheetView.layer.shadowColor = UIColor.black.cgColor
        sheetView.layer.shadowOffset = CGSize(width: 0, height: 8)
        sheetView.layer.shadowOpacity = 0.12
        sheetView.layer.shadowRadius = 14
        sheetView.clipsToBounds = false
        view.addSubview(sheetView)
        
        // Grabber
        let grabber = UIView()
        grabber.translatesAutoresizingMaskIntoConstraints = false
        grabber.backgroundColor = Theme.border.withAlphaComponent(0.7)
        grabber.layer.cornerRadius = 2.5
        sheetView.addSubview(grabber)
        
        // Header
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont(name: "Georgia-Bold", size: 17) ?? .boldSystemFont(ofSize: 17)
        titleLabel.textColor = Theme.text
        titleLabel.text = "Up Next Queue"
        sheetView.addSubview(titleLabel)
        
        let subLabel = UILabel()
        subLabel.translatesAutoresizingMaskIntoConstraints = false
        subLabel.font = UIFont(name: "Georgia-Italic", size: 12) ?? .italicSystemFont(ofSize: 12)
        subLabel.textColor = Theme.secondaryText
        subLabel.text = "\(queue.count) songs in queue"
        queueSheetCountLabel = subLabel
        sheetView.addSubview(subLabel)
        
        let closeBtn = UIButton(type: .system)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)), for: .normal)
        closeBtn.tintColor = Theme.secondaryText.withAlphaComponent(0.7)
        closeBtn.addTarget(self, action: #selector(dismissCustomBottomSheet), for: .touchUpInside)
        sheetView.addSubview(closeBtn)
        
        let divider = UIView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.backgroundColor = Theme.border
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
}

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
