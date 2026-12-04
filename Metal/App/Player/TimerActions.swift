import PlayerUI
import Design
import Player
import Library
import UIKit
import AVFoundation

extension ViewController {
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
