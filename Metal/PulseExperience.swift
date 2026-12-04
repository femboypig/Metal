import Foundation

/// Presentation only: playback and queue ownership stay in the existing player.
struct PulseHeroState {
    let hasPlayer: Bool
    let isVibe: Bool
    let isPlaying: Bool
    let hasTracks: Bool

    var title: String { hasPlayer && !isVibe ? "Now Playing" : "Your vibe." }
    var accessibilityLabel: String {
        if isPlaying { return "Pause" }
        return hasPlayer ? "Resume" : "Play your vibe"
    }
    var isEnabled: Bool { hasPlayer || hasTracks }
    var resumesPlayback: Bool { hasPlayer }
}

struct LibraryDrawerGeometry {
    static let searchOverscan = 10.0
    static let collapsedTopSpacing = 10.0 + 56.0 + searchOverscan
    static let miniPlayerHeight = 60.0
    static let miniPlayerBottomSpacing = 8.0
    let miniPlayerTop: Double
    let expandedTop: Double
    let collapsedTop: Double
    var travel: Double { max(0, collapsedTop - expandedTop) }

    init(safeTop: Double, safeBottom: Double, containerHeight: Double) {
        self.init(safeTop: safeTop, miniPlayerTop: containerHeight - safeBottom
            - Self.miniPlayerBottomSpacing - Self.miniPlayerHeight)
    }

    init(safeTop: Double, miniPlayerTop: Double) {
        self.miniPlayerTop = miniPlayerTop
        expandedTop = safeTop + 92 - Self.searchOverscan
        // 44 pt search field + 12 pt panel reveal; the mini-player never moves.
        collapsedTop = max(expandedTop, miniPlayerTop - Self.collapsedTopSpacing)
    }

    func top(progress: Double) -> Double { expandedTop + travel * min(1, max(0, progress)) }
    func destination(progress: Double, velocity: Double) -> Double {
        guard travel > 0 else { return 0 }
        return min(1, max(0, progress + velocity * 0.18 / travel)) > 0.5 ? 1 : 0
    }
}


struct LibraryDrawerMotion {
    static func step(position: Double, velocity: Double, target: Double, delta: Double)
        -> (position: Double, velocity: Double, finished: Bool) {
        let dt = min(1.0 / 30, max(0, delta))
        let nextVelocity = velocity + ((target - position) * 190 - velocity * 28) * dt
        let next = min(1, max(0, position + nextVelocity * dt))
        let finished = abs(target - next) < 0.0007 && abs(nextVelocity) < 0.01
        return (finished ? target : next, nextVelocity, finished)
    }
}
