import AVFoundation

package final class Sleep {
    private var deadline: Timer?
    private var fadeTimer: Timer?
    private weak var fadePlayer: AVAudioPlayer?
    private var volume: Float = 1

    package private(set) var endDate: Date?
    package var isFading: Bool { fadeTimer != nil }

    package func schedule(minutes: Double, expiring: @escaping () -> Void) -> Bool {
        guard minutes.isFinite, minutes > 0 else { return false }
        cancel()
        let seconds = minutes * 60
        endDate = Date().addingTimeInterval(seconds)
        deadline = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in expiring() }
        return true
    }

    package func cancel() {
        cancelFade()
        clearDeadline()
    }

    package func clearDeadline() {
        deadline?.invalidate()
        deadline = nil
        endDate = nil
    }

    package func cancelFade() {
        fadeTimer?.invalidate()
        fadeTimer = nil
        fadePlayer?.volume = volume
        fadePlayer = nil
    }

    package func fade(_ player: AVAudioPlayer, current: @escaping () -> AVAudioPlayer?,
                      finished: @escaping (AVAudioPlayer) -> Void) {
        fadePlayer = player
        let initialVolume = player.volume
        volume = initialVolume
        let started = ProcessInfo.processInfo.systemUptime
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak player] timer in
            guard let player, current() === player else {
                timer.invalidate()
                return
            }
            let progress = min(1, (ProcessInfo.processInfo.systemUptime - started) / 5)
            player.volume = initialVolume * Float(1 - progress)
            if progress >= 1 { finished(player) }
        }
    }

    deinit {
        deadline?.invalidate()
        fadeTimer?.invalidate()
    }
}
