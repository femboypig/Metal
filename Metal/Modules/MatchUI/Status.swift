import Foundation

/// Presentation only: playback and queue ownership stay in the existing player.
package struct Status {
    package let hasPlayer: Bool
    package let isVibe: Bool
    package let isPlaying: Bool
    package let hasTracks: Bool

    package init(hasPlayer: Bool, isVibe: Bool, isPlaying: Bool, hasTracks: Bool) {
        self.hasPlayer = hasPlayer
        self.isVibe = isVibe
        self.isPlaying = isPlaying
        self.hasTracks = hasTracks
    }

    package var title: String { hasPlayer && !isVibe ? "Now Playing" : "Your vibe." }
    package var accessibilityLabel: String {
        if isPlaying { return "Pause" }
        return hasPlayer ? "Resume" : "Play your vibe"
    }
    package var isEnabled: Bool { hasPlayer || hasTracks }
    package var resumesPlayback: Bool { hasPlayer }
}

