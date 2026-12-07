#if os(iOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Observe touches on the backdrop without taking gestures from the controls or drawer.
final class PulseTouch: UIGestureRecognizer {
    private weak var wave: Wave?
    private weak var finger: UITouch?
    private var last = CGPoint.zero
    private var lastTime: TimeInterval = 0

    init(wave: Wave) {
        self.wave = wave
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, let wave, let touch = touches.first else { return }
        var target = touch.view
        while let current = target, current !== view {
            if current is UIControl || current is UIScrollView {
                state = .failed
                return
            }
            target = current.superview
        }
        let point = touch.location(in: wave)
        guard wave.ripple(at: point, strength: 1) else {
            state = .failed
            return
        }
        finger = touch
        last = point
        lastTime = touch.timestamp
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let wave, let finger, touches.contains(finger) else { return }
        let point = finger.location(in: wave)
        let distance = hypot(point.x - last.x, point.y - last.y)
        let elapsed = finger.timestamp - lastTime
        guard elapsed >= 0.10, distance > 28 || (elapsed > 0.14 && distance > 11) else { return }
        if wave.ripple(at: point, strength: Float(min(0.72, 0.36 + distance / 105))) {
            last = point
            lastTime = finger.timestamp
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let finger, touches.contains(finger) { state = .failed }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = .failed
    }

    override func reset() {
        super.reset()
        finger = nil
    }
}
#endif
