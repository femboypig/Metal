import Player
import Library
//
//  ViewController+TableView.swift
//  Metal
//

import UIKit

extension ViewController {

    var trackCellStyle: TrackCell.Style {
        .init(primary: primaryTextColor(), secondary: secondaryTextColor(), border: cardBorderColor())
    }

    // MARK: - UITableViewDataSource
    
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return filteredTracks.count
    }
    
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: TrackCell.identifier, for: indexPath) as! TrackCell
        let track = filteredTracks[indexPath.row]
        let isPlaying = (playback.audio != nil && playback.audio?.url == track.url)
        
        cell.configure(with: track, index: indexPath.row, isPlaying: isPlaying, colors: self.trackCellStyle, duration: self.formatTime(track.duration))
        
        return cell
    }
    
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        return 56.0
    }
    
    // MARK: - UITableViewDelegate

    func refreshVisiblePlaybackRows() {
        for path in tableView.indexPathsForVisibleRows ?? [] where filteredTracks.indices.contains(path.row) {
            guard let cell = tableView.cellForRow(at: path) as? TrackCell else { continue }
            let track = filteredTracks[path.row]
            cell.updatePlaybackStyle(for: track.url, playing: playback.audio?.url == track.url, colors: trackCellStyle)
        }
    }
    
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        recordManualSelection(for: filteredTracks[indexPath.row])
        playback.source = listeningSourceForActiveFilter
        playback.items = filteredTracks
        playback.context = activeFilterHeaderTitle()
        playback.index = indexPath.row
        if playback.shuffle {
            rebuildShuffleQueue()
        }
        playCurrentTrack()
    }
    
    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPath.row < filteredTracks.count else { return nil }
        let track = filteredTracks[indexPath.row]
        
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            return self?.makeTrackContextMenu(for: track, at: indexPath.row, isPlayer: false)
        }
    }
    
    func tableView(_ tableView: UITableView, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration, animator: UIContextMenuInteractionCommitAnimating) {
        animator.addCompletion { [weak self] in
            guard let indexPath = configuration.identifier as? IndexPath,
                  let self = self,
                  indexPath.row < self.filteredTracks.count else { return }
            self.tableView(self.tableView, didSelectRowAt: indexPath)
        }
    }
}

extension ViewController: UITableViewDataSourcePrefetching {
    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        for path in indexPaths where filteredTracks.indices.contains(path.row) {
            Track.prepareThumbnail(for: filteredTracks[path.row].url, visible: false)
        }
    }
}

// MARK: - CylinderTableView Subclass

class CylinderTableView: UITableView {
    var onLayoutSubviews: (() -> Void)?
    
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayoutSubviews?()
    }
}
