import Design
//
//  TrackCell.swift
//  Metal
//

import UIKit

package final class TrackCell: UITableViewCell {
    package static let identifier = "TrackCell"
    
    let mainHorizontalStack = UIStackView()
    let leftStack = UIStackView()
    let indexLabel = UILabel()
    let playingThumbnail = GlassArtworkImageView()
    
    let textStack = UIStackView()
    let titleLabel = UILabel()
    let artistLabel = UILabel()
    
    let durationLabel = UILabel()
    let dividerLine = UIView()
    private var artworkURL: URL?
    private var artworkTitle: String?
    
    package override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupViews()
        NotificationCenter.default.addObserver(self, selector: #selector(artworkDidLoad(_:)),
            name: .metalTrackArtworkDidLoad, object: nil)
    }
    
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    package override func prepareForReuse() {
        super.prepareForReuse()
        titleLabel.text = nil
        artistLabel.text = nil
        durationLabel.text = nil
        contentView.layer.transform = CATransform3DIdentity
        contentView.alpha = 1.0
    }
    
    private func setupViews() {
        backgroundColor = .clear
        selectionStyle = .none
        
        mainHorizontalStack.translatesAutoresizingMaskIntoConstraints = false
        mainHorizontalStack.axis = .horizontal
        mainHorizontalStack.spacing = 12
        mainHorizontalStack.alignment = .center
        contentView.addSubview(mainHorizontalStack)
        
        leftStack.axis = .horizontal
        leftStack.spacing = 8
        leftStack.alignment = .center
        mainHorizontalStack.addArrangedSubview(leftStack)
        
        indexLabel.font = UIFont(name: "Georgia-Italic", size: 14)
        indexLabel.translatesAutoresizingMaskIntoConstraints = false
        indexLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        indexLabel.setContentHuggingPriority(.required, for: .horizontal)
        indexLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        indexLabel.textAlignment = .left
        leftStack.addArrangedSubview(indexLabel)
        
        playingThumbnail.contentMode = .scaleAspectFill
        playingThumbnail.layer.cornerRadius = 4
        playingThumbnail.clipsToBounds = true
        playingThumbnail.layer.borderWidth = 0.5
        playingThumbnail.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            playingThumbnail.widthAnchor.constraint(equalToConstant: 28),
            playingThumbnail.heightAnchor.constraint(equalToConstant: 28)
        ])
        leftStack.addArrangedSubview(playingThumbnail)
        
        textStack.axis = .vertical
        textStack.spacing = 2
        mainHorizontalStack.addArrangedSubview(textStack)
        
        titleLabel.font = UIFont(name: "Georgia-Bold", size: 14)
        textStack.addArrangedSubview(titleLabel)
        
        artistLabel.font = UIFont.systemFont(ofSize: 10, weight: .bold)
        textStack.addArrangedSubview(artistLabel)
        
        durationLabel.font = UIFont(name: "Georgia-Italic", size: 12)
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        durationLabel.textAlignment = .right
        mainHorizontalStack.addArrangedSubview(durationLabel)
        
        dividerLine.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(dividerLine)

        NSLayoutConstraint.activate([
            mainHorizontalStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            mainHorizontalStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            mainHorizontalStack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            
            dividerLine.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            dividerLine.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
            dividerLine.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            dividerLine.heightAnchor.constraint(equalToConstant: 0.5)
        ])
    }
    
    package struct Style {
        package let primary: UIColor
        package let secondary: UIColor
        package let border: UIColor

        package init(primary: UIColor, secondary: UIColor, border: UIColor) {
            self.primary = primary
            self.secondary = secondary
            self.border = border
        }
    }

    package func configure(with track: Track, index: Int, isPlaying: Bool, colors: Style, duration: String) {
        titleLabel.textColor = colors.primary
        artistLabel.textColor = colors.secondary
        durationLabel.textColor = colors.secondary
        indexLabel.textColor = colors.secondary
        dividerLine.backgroundColor = colors.border
        playingThumbnail.layer.borderColor = colors.border.cgColor
        
        indexLabel.text = String(format: "%02d", index + 1)
        titleLabel.text = track.title
        
        if track.artist != "Unknown Artist" && !track.artist.isEmpty {
            artistLabel.text = track.artist.uppercased()
            artistLabel.isHidden = false
        } else {
            artistLabel.text = ""
            artistLabel.isHidden = true
        }
        
        durationLabel.text = duration
        
        let changedTrack = artworkURL != track.url
        artworkURL = track.url
        artworkTitle = track.title
        let thumbnail = track.cachedThumbnail
        if changedTrack || thumbnail != nil {
            playingThumbnail.setArtwork(thumbnail, seed: track.title)
        }
        Track.prepareThumbnail(for: track.url)
        updatePlaybackStyle(for: track.url, playing: isPlaying, colors: colors)
    }

    package func updatePlaybackStyle(for url: URL, playing: Bool, colors: Style) {
        guard artworkURL == url else { return }
        titleLabel.textColor = playing ? UIColor(red: 0.93, green: 0.47, blue: 0.31, alpha: 1.0) : colors.primary
    }

    @objc private func artworkDidLoad(_ notification: Notification) {
        guard let artworkURL, notification.userInfo?["url"] as? URL == artworkURL,
              let image = Track(url: artworkURL).cachedThumbnail else { return }
        playingThumbnail.setArtwork(image, seed: artworkTitle)
    }
}
